module Ai
  # Runs one query the AI assistant wrote, read-only, on the views the user may read (Ai::Catalog.views_for):
  #
  # * one SELECT (or WITH … SELECT), no other statement, no writes, no system tables or functions;
  # * every table it reads is one of the user's views (unqualified or ai.<view>), or a name its own WITH defines;
  # * in a read-only transaction with search_path = ai and a time limit, as the role sash_ai_reader when the database
  #   has it (it may read the ai views and nothing else), and rolled back after;
  # * at most MAX_ROWS rows come back, each value cut to MAX_CELL characters.
  #
  #   Ai::SqlRunner.new(%w[orders products]).run("SELECT …")   # => { columns:, rows:, row_count:, truncated: }
  class SqlRunner
    class Rejected < StandardError; end

    MAX_ROWS = 200
    MAX_CELL = 300
    TIMEOUT_MS = 8_000
    READER_ROLE = "sash_ai_reader".freeze
    FORBIDDEN = /\b(insert|update|delete|merge|drop|alter|create|grant|revoke|truncate|copy|call|do|execute|prepare|deallocate|
                   lock|vacuum|analyze|refresh|listen|notify|unlisten|set|reset|comment|security|into|import|load|discard|
                   checkpoint|cluster|reindex)\b/xi
    SYSTEM = /\b(pg_\w+|information_schema|current_setting|set_config|dblink\w*|lo_\w+|query_to_\w+|txid_\w+|nextval|setval|
                 currval|version|inet_\w+|current_user|session_user|current_role|user)\b/xi
    TABLE_FUNCTIONS = %w[generate_series unnest jsonb_array_elements jsonb_each jsonb_array_elements_text].freeze

    def initialize(views)
      @views = views
    end

    def run(sql)
      query = check(sql)
      conn = ActiveRecord::Base.connection
      result = nil
      reader = reader_role?(conn) # checked before the transaction: an error inside it would abort every query after
      conn.transaction(requires_new: true) do
        conn.execute("SET TRANSACTION READ ONLY")
        conn.execute("SET LOCAL statement_timeout = #{TIMEOUT_MS}")
        conn.execute("SET LOCAL search_path = ai")
        conn.execute("SET LOCAL ROLE #{READER_ROLE}") if reader
        result = conn.exec_query("SELECT * FROM (#{query}) AS ai_result LIMIT #{MAX_ROWS + 1}")
        raise ActiveRecord::Rollback
      end
      rows = result.rows.first(MAX_ROWS).map { |row| row.map { |value| cell(value) } }
      { columns: result.columns, rows: rows, row_count: rows.size, truncated: result.rows.size > MAX_ROWS }
    rescue ActiveRecord::StatementInvalid => e
      raise Rejected, "The database refused the query: #{e.cause&.message.to_s.lines.first.presence&.strip || e.message.lines.first.strip}"
    end

    private

    # The query, checked: one read-only SELECT on the user's views. Raises Rejected with what to fix.
    def check(sql)
      text = sql.to_s.gsub(%r{/\*.*?\*/}m, " ").gsub(/--[^\n]*/, " ").strip.sub(/;\s*\z/, "")
      raise Rejected, "Empty query." if text.empty?
      raise Rejected, "One query only (no ';')." if text.include?(";")
      raise Rejected, "Only SELECT queries (or WITH … SELECT)." unless text.match?(/\A(select|with)\b/i)

      bare = text.gsub(/'(?:[^']|'')*'/, "''") # string literals out of the way
      raise Rejected, "Only reading is allowed: #{bare[FORBIDDEN]} is not." if bare.match?(FORBIDDEN)
      raise Rejected, "System tables and functions are not allowed (#{bare[SYSTEM]})." if bare.match?(SYSTEM)
      raise Rejected, "Only the data listed can be read (no other schemas)." if bare.match?(/\b(public|pg_catalog|pg_toast)\s*\./i)

      ctes = bare.scan(/(?:\bwith\s+(?:recursive\s+)?|,\s*)([a-z_]\w*)\s+as\s*\(/i).flatten.map(&:downcase)
      bare.scan(/\b(?:from|join)\s+([a-z_][\w.]*)(\s*\()?/i).each do |name, call|
        name = name.downcase
        next if call && TABLE_FUNCTIONS.include?(name)

        table = name.delete_prefix("ai.")
        next if ctes.include?(table) || (@views.include?(table) && !table.include?("."))

        raise Rejected, "#{name} is not one of the data you can read here. Use: #{@views.join(', ')}."
      end
      text
    end

    def reader_role?(conn)
      return @reader_role unless @reader_role.nil?

      # By oid from pg_roles: no row (false) when the role was never made (the migration needs CREATEROLE), where
      # pg_has_role(name) raises "role does not exist".
      @reader_role = conn.select_value(<<~SQL.squish) == true
        SELECT pg_has_role(current_user, oid, 'MEMBER') FROM pg_roles WHERE rolname = #{conn.quote(READER_ROLE)}
      SQL
    rescue ActiveRecord::StatementInvalid
      @reader_role = false
    end

    def cell(value)
      case value
      when nil, true, false, Integer then value
      when BigDecimal then value.frac.zero? ? value.to_i : value.to_f
      when Float then value
      when Date, Time then value.iso8601
      else value.to_s.first(MAX_CELL)
      end
    end
  end
end
