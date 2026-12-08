module Ai
  # Generates one cached Part insight in a single model call using fixed aggregate SQL queries on the `ai` schema views
  # via Ai::SqlRunner (no model call to write SQL). Shared across businesses (DTP and GMBH).
  class PartInsight
    VIEWS = %w[orders status_marks invoice_lines vendor_pos moq_alerts price_changes products vendor_products].freeze

    def self.call(part_number:, client: nil)
      new(part_number: part_number, client: client).call
    end

    def initialize(part_number:, client: nil)
      @part_number = OrderRows::Normalizer.part_number(part_number)
      raise ArgumentError, "part_number is required" if @part_number.blank?

      @client = client
    end

    def call
      figures = gather_figures
      res = JsonInsight.complete(system: system_prompt, user: figures.to_json, client: @client)
      data = res[:data]

      summary = data["summary"].to_s.strip
      raise ChatClient::Error, "The AI provider returned an empty part insight." if summary.blank?

      points = JsonInsight.clean_list(data["points"], limit: 8)
      { summary: summary, points: points, usage: res[:usage], provider: res[:provider], model: res[:model] }
    end

    private

    def gather_figures
      runner = SqlRunner.new(VIEWS)
      conn = ActiveRecord::Base.connection
      part_sql = conn.quote(@part_number)
      today = Time.find_zone!(AppConfig.ageing_time_zone).today
      today_sql = conn.quote(today.iso8601)

      {
        part_number: @part_number,
        as_of: today.iso8601,
        product: query_hashes(runner, <<~SQL).first,
          SELECT part_number, description, commodity_type, sash_part, moq, moq_sets, pack_size, customer_price, discontinued
          FROM products
          WHERE part_number = #{part_sql}
          LIMIT 1
        SQL
        orders_by_business_status: query_hashes(runner, <<~SQL),
          SELECT business,
                 order_type,
                 COALESCE(status_mark, 'none') AS status_label,
                 COUNT(*) AS lines_count,
                 COALESCE(SUM(effective_qty), 0) AS total_qty,
                 COUNT(*) FILTER (WHERE ship_date < #{today_sql} AND COALESCE(status_mark, 'none') IN ('none', 'received')) AS overdue_count,
                 COALESCE(SUM(effective_qty) FILTER (WHERE ship_date < #{today_sql} AND COALESCE(status_mark, 'none') IN ('none', 'received')), 0) AS overdue_qty
          FROM orders
          WHERE part_number = #{part_sql}
          GROUP BY business, order_type, COALESCE(status_mark, 'none')
          ORDER BY business, order_type, status_label
        SQL
        status_marks: query_hashes(runner, <<~SQL),
          SELECT business, kind, COUNT(*) AS mark_count, MAX(delivered_on) AS latest_on
          FROM status_marks
          WHERE part_number = #{part_sql}
          GROUP BY business, kind
          ORDER BY business, kind
        SQL
        invoices: query_hashes(runner, <<~SQL),
          SELECT business, kind, COUNT(DISTINCT invoice_number) AS invoice_count, COALESCE(SUM(qty), 0) AS total_qty, MAX(invoice_date) AS latest_date
          FROM invoice_lines
          WHERE part_number = #{part_sql}
          GROUP BY business, kind
          ORDER BY business, kind
        SQL
        vendor_pos: query_hashes(runner, <<~SQL),
          SELECT business,
                 vendor_name,
                 COUNT(*) AS po_count,
                 COALESCE(SUM(qty), 0) AS ordered_qty,
                 COALESCE(SUM(received_qty), 0) AS received_qty,
                 COALESCE(SUM(GREATEST(qty - received_qty, 0)), 0) AS to_receive_qty,
                 COUNT(*) FILTER (WHERE goods_received_at IS NULL AND qty > received_qty) AS open_po_count
          FROM vendor_pos
          WHERE part_number = #{part_sql}
          GROUP BY business, vendor_name
          ORDER BY to_receive_qty DESC, vendor_name
          LIMIT 10
        SQL
        moq_alerts: query_hashes(runner, <<~SQL),
          SELECT business, detected_at, po_number, order_type, ship_date, qty, moq, firm_qty, po_issued_qty, new_alert
          FROM moq_alerts
          WHERE part_number = #{part_sql}
          ORDER BY detected_at DESC
          LIMIT 5
        SQL
        recent_price_changes: query_hashes(runner, <<~SQL),
          SELECT kind, vendor_name, old_amount, new_amount, old_set_amount, new_set_amount, currency, source, changed_at
          FROM price_changes
          WHERE part_number = #{part_sql}
          ORDER BY changed_at DESC
          LIMIT 5
        SQL
        vendors: query_hashes(runner, <<~SQL)
          SELECT vendor_name, price_amount, set_price_amount, price_currency, moq, moq_sets, available_qty
          FROM vendor_products
          WHERE part_number = #{part_sql}
          ORDER BY vendor_name
          LIMIT 5
        SQL
      }
    end

    def query_hashes(runner, sql)
      res = runner.run(sql.squish)
      cols = res[:columns]
      res[:rows].map { |row| cols.zip(row).to_h }
    end

    def system_prompt
      <<~TEXT.squish
        You are a concise supply-chain analyst for SASH Autotech (John Deere supplier: dtp = Wood Dale US, gmbh = Faridabad).
        Summarise where this part stands across DTP and GMBH using ONLY the JSON figures provided. Every number must match the JSON; never invent figures.
        In orders_by_business_status, open orders are Firm/Order lines with status_label <> 'outbound' (none/received = still to dispatch; dispatched/inbound = in transit; outbound = delivered to Deere).
        Leave out any topic with nothing to report. Plain text only (no markdown, no tables, no "Needs action:" or footer lines).
        Reply with ONLY valid JSON (no markdown fences):
        {"summary":"2-3 crisp sentences summarizing where this part stands across DTP and GMBH","points":["up to 8 short bullet points with figures covering orders (total & open by business/status), dispatched/in-transit/delivered, overdue open orders, vendor POs placed & still to receive, MOQ alerts, and recent price changes"]}
      TEXT
    end
  end
end
