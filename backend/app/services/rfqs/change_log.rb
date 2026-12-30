module Rfqs
  # The working sheet's Log (client feedback 24 Dec 2026, point 1): part-wise what changed on an RFQ, when and by whom,
  # from the AuditLog rows about it. People's changes (SASH PN, commodity letter, prices, Quote / NQ, drawings, sends to
  # suppliers, the RFQ's own columns) and what JDSN reads changed (Rfqs::SyncLog, "JDSN sync"; from 24 Dec 2026 on,
  # nothing was recorded before). One audit row may make several lines: a decision on five parts is five lines, each
  # with its part. Views and downloads that change nothing (a drawing opened, the working sheet downloaded) are left out.
  #
  #   log = Rfqs::ChangeLog.new(rfq)
  #   log.entries   # => [{ id:, at:, who:, who_key:, type:, type_label:, quote_number:, part_number:, sash_pn:, group:, text: }], latest first
  #   log.options(entries)   # => { parts:, who:, types: } for the filters
  #   log.filter(entries, part: "NS950", who: "sync", type: "drawing", from: Date, to: Date)
  #   log.part_wise(entries)   # => the same, part by part in the sheet's order (the whole RFQ's last), each latest first
  #   log.group_counts(entries)   # => { group => changes }
  class ChangeLog
    ACTIONS = %w[rfq.line_updated rfq.part_decision rfq.drawing_sanitised rfq.requirement_edited rfq.drawing_comment_confirmed
                 rfq.drawing_comment_cancelled rfq.sent_to_supplier rfq.supplier_send_taken_back rfq.updated
                 rfq.quote_submitted_undone rfq.archived rfq.unarchived rfq.details_requested rfq.shop_lookup_requested
                 rfq.shop_price_requested rfq.supplier_pack_downloaded rfq.details_synced rfq.sync_change].freeze
    # Rows written by a JDSN read without a person: "JDSN sync". Other rows without a person are the app's own daily
    # work (archiving after the due date): "System".
    SYNC_ACTIONS = %w[rfq.details_synced rfq.sync_change].freeze
    # An RFQ's history stays small (tens to hundreds of rows); this only keeps one gone wrong from loading without end.
    MAX_ROWS = 5000
    # The Type filter, in this order.
    TYPES = {
      "sash_pn" => "SASH PN", "commodity" => "Commodity letter", "online_price" => "Online price",
      "sash_values" => "MOQ / Price / Tooling cost", "supplier_price" => "Supplier price", "weight" => "Weight",
      "internal_comment" => "Comment", "quoted_supplier" => "Quoted supplier", "decision" => "Quote / NQ",
      "supplier" => "Sent to supplier", "drawing" => "Drawings", "comment" => "No-drawing comment",
      "part" => "Parts added / removed", "part_fields" => "Part details (JDSN)", "due_date" => "Due date", "rfq" => "RFQ",
      "read" => "Read from JDSN / lookups", "download" => "Supplier pack"
    }.freeze
    SASH_FIELDS = { "sash_moq" => "MOQ", "sash_price" => "Price", "sash_tooling_cost" => "Tooling cost" }.freeze
    PART_FIELDS = {
      "part_number" => "Deere PN", "revision" => "Revision", "description" => "Description", "unit" => "Unit", "usage" => "Usage",
      "eau" => "EAU", "moq" => "Order quantity", "first_use_date" => "First use date", "buyer" => "Buyer",
      "request_purpose" => "Request purpose", "parts_usage_type" => "Parts usage type", "drawing_status" => "Drawing"
    }.freeze
    RFQ_FIELDS = {
      "description" => "Description", "program" => "Program", "units" => "Unit(s)", "rfq_type" => "Type",
      "request_purpose" => "Request purpose", "quote_status" => "Quote status"
    }.freeze
    DRAWING_STATUS = { "found" => "has drawing", "none" => "no drawing", "unknown" => "not checked" }.freeze
    DATE_FIELDS = %w[first_use_date].freeze
    # The group of the changes about the whole RFQ, not one part (#part_wise).
    WHOLE_RFQ = "rfq".freeze

    def initialize(rfq)
      @rfq = rfq
      lines = rfq.lines.order(:quote_number).to_a
      @lines = lines
      @by_quote = lines.index_by(&:quote_number)
      @by_part = lines.reverse.index_by { |l| SashPartNumber.bare(l.part_number) }.except("")
      ids = lines.to_h { |l| [ l.id, l ] }
      @by_drawing = RfqDrawing.where(rfq_line_id: ids.keys).pluck(:filename, :rfq_line_id).to_h { |name, line_id| [ name, ids[line_id] ] }
    end

    def entries
      logs = AuditLog.where(subject_type: "Rfq", subject_id: @rfq.id, action: ACTIONS).includes(:user)
                     .order(created_at: :desc, id: :desc).limit(MAX_ROWS)
      logs.flat_map do |log|
        who_key, who = who(log)
        expand(log).each_with_index.map do |(type, part, text), i|
          { id: "#{log.id}-#{i}", at: log.created_at, who: who, who_key: who_key, type: type, type_label: TYPES[type],
            quote_number: part&.dig(:quote_number), part_number: part&.dig(:part_number), sash_pn: part&.dig(:sash_pn),
            group: group_of(part), text: text }
        end
      end
    end

    # What the filters offer: the RFQ's parts (listed first), the people (and JDSN sync / System) and the types in the log.
    def options(entries)
      parts = @lines.sort_by { |l| [ l.listed ? 0 : 1, l.quote_number.to_s ] }
                    .map { |l| { quote_number: l.quote_number, part_number: l.part_number, sash_pn: l.sash_pn, listed: l.listed } }
      who = entries.map { |e| { key: e[:who_key], name: e[:who] } }.uniq.sort_by { |w| [ w[:key].start_with?("u") ? 0 : 1, w[:name].to_s.downcase ] }
      present = entries.to_set { |e| e[:type] }
      { parts: parts, who: who, types: TYPES.select { |k, _| present.include?(k) }.map { |k, label| { key: k, label: label } } }
    end

    # `part`: letters and digits of a Deere PN, SASH PN or quote number (part of one is enough); `who`: who_keys and
    # `type`: TYPES keys, one or several joined by commas (the Filter panel's choices); `from` / `to`: days (India time,
    # as the app shows times). Blank filters are left out.
    def filter(entries, part: nil, who: nil, type: nil, from: nil, to: nil)
      term = SashPartNumber.bare(part)
      whos = who.to_s.split(",").map(&:strip).reject(&:empty?)
      types = type.to_s.split(",").map(&:strip).reject(&:empty?)
      entries.select do |e|
        (term.empty? || [ e[:part_number], e[:sash_pn], e[:quote_number] ].any? { |v| SashPartNumber.bare(v).include?(term) }) &&
          (whos.empty? || whos.include?(e[:who_key])) && (types.empty? || types.include?(e[:type])) &&
          (from.nil? || e[:at].in_time_zone.to_date >= from) && (to.nil? || e[:at].in_time_zone.to_date <= to)
      end
    end

    # Part-wise (feedback: the Log shows each part's changes together): the RFQ's parts in the working sheet's order (listed
    # parts first, then by quote #), then parts no longer on the RFQ, then the whole RFQ's changes; each part's latest
    # first (`entries` come latest first, and the sort keeps that order inside a part).
    def part_wise(entries)
      rank = @lines.sort_by { |l| [ l.listed ? 0 : 1, l.quote_number.to_s ] }.each_with_index.to_h { |l, i| [ group_of(quote_number: l.quote_number), i ] }
      entries.each_with_index.sort_by do |e, i|
        place = e[:group] == WHOLE_RFQ ? [ 2, 0 ] : rank.key?(e[:group]) ? [ 0, rank[e[:group]] ] : [ 1, e[:group] ]
        [ place, i ]
      end.map(&:first)
    end

    # How many changes each part (group) has in `entries`: shown in each part's heading, also on a page that starts
    # half-way through a part.
    def group_counts(entries)
      entries.each_with_object(Hash.new(0)) { |e, counts| counts[e[:group]] += 1 }
    end

    private

    # The part an entry is about, as one key: "q:<quote #>", else "p:<Deere PN>", else WHOLE_RFQ.
    def group_of(part)
      return "q:#{part[:quote_number]}" if part&.dig(:quote_number).present?
      return "p:#{SashPartNumber.bare(part[:part_number])}" if part&.dig(:part_number).present?

      WHOLE_RFQ
    end

    def who(log)
      return [ "u#{log.user_id}", log.user&.name || "User #{log.user_id}" ] if log.user_id
      return [ "sync", "JDSN sync" ] if SYNC_ACTIONS.include?(log.action)

      [ "system", "System" ]
    end

    # [[type, part or nil, text]] of one audit row.
    def expand(log)
      m = log.metadata
      case log.action
      when "rfq.line_updated" then line_updated(m)
      when "rfq.part_decision"
        Array(m["parts"]).map { |p| [ "decision", part(p["quote_number"], p["part_number"]), decision_text(m["decision"], p["was"]) ] }
      when "rfq.drawing_sanitised"
        [ [ "drawing", part(nil, m["part_number"]) || drawing_part(m["drawing"]),
            "Drawing sanitised#{": #{m['drawing']}" if m['drawing']}#{warnings(m['warnings'])}" ] ]
      when "rfq.requirement_edited"
        [ [ "drawing", part(m["quote_number"], m["part_number"]) || drawing_part(m["drawing"]),
            "Standard note edited: #{m['reference']}#{" (drawing #{m['drawing']})" if m['drawing']}" ] ]
      when "rfq.drawing_comment_confirmed"
        Array(m["quote_numbers"]).map { |q| [ "comment", part(q, nil), "Asked Deere for the drawing: “no drawing” comment confirmed for JDSN" ] }
      when "rfq.drawing_comment_cancelled"
        [ [ "comment", part(m["quote_number"], m["part_number"]), "“No drawing” comment taken back before it was posted" ] ]
      when "rfq.sent_to_supplier"
        Array(m["parts"]).map do |p|
          files = Array(p["files"]).size
          [ "supplier", part(p["quote_number"], p["part_number"], p["sash_pn"]),
            "Sent to supplier #{m['vendor']}#{" (#{files} drawing#{'s' unless files == 1})" if files.positive?}" ]
        end
      when "rfq.supplier_send_taken_back"
        [ [ "supplier", nil, "Email to #{m['vendor']} not sent: #{Array(m['problems']).join(' ')}".strip ] ]
      when "rfq.updated" then rfq_updated(m)
      when "rfq.quote_submitted_undone"
        was, now = m["quote_submitted"]
        [ [ "rfq", nil, "Quote submitted undone: #{yes_no(was)} → #{yes_no(now)}" ] ]
      when "rfq.archived" then archived(log, m)
      when "rfq.unarchived"
        taken = Array(m["auto_decisions_taken_back"]).size
        [ [ "rfq", nil, "Back from the archive: due date moved to #{day(m['due_date'])}#{"; #{taken} automatic NQ taken back" if taken.positive?}" ] ]
      when "rfq.details_requested" then [ [ "read", nil, "Asked to read the RFQ from JDSN now" ] ]
      when "rfq.shop_lookup_requested" then [ [ "read", nil, "Deere shop lookup asked (links, photos)" ] ]
      when "rfq.shop_price_requested" then [ [ "read", nil, "Online price lookup asked (Deere shop)" ] ]
      when "rfq.supplier_pack_downloaded"
        files = Array(m["files"]).size
        [ [ "download", nil, "Supplier pack downloaded (#{files} drawing#{'s' unless files == 1})" ] ]
      when "rfq.details_synced"
        text = "Read from JDSN: #{m['lines']} part#{'s' unless m['lines'] == 1}, #{m['without_drawing']} without drawing"
        text += ", #{m['errors']} problem#{'s' unless m['errors'] == 1}" if m["errors"].to_i.positive?
        [ [ "read", nil, text ] ]
      when "rfq.sync_change" then sync_change(m)
      else []
      end
    end

    # A working sheet edit: one line per kind of change (SASH PN, letter, online price, supplier, MOQ / Price / Tooling,
    # weight, supplier price, comment).
    # Rows saved before 24 Dec 2026 hold the old and new values of the SASH PN and MOQ / Price / Tooling only.
    def line_updated(m)
      changes = Array(m["changes"])
      p = part(m["quote_number"], m["part_number"])
      out = []
      was, now = m["sash_pn"]
      out << [ "sash_pn", p, "SASH PN: #{was || 'none'} → #{now || 'none'}" ] if m["sash_pn"].is_a?(Array) && was != now
      if changes.include?("commodity_letter")
        pair = m["commodity_letter"]
        out << [ "commodity", p, pair.is_a?(Array) ? "Commodity letter: #{letter(pair[0])} → #{letter(pair[1])}" : "Commodity letter changed" ]
      end
      if changes.intersect?(%w[online_price price_currency price_source price_note])
        out << [ "online_price", p, online_price_text(m) ]
      end
      if changes.include?("quoted_vendor_id")
        pair = m["quoted_vendor"]
        out << [ "quoted_supplier", p, pair.is_a?(Array) ? "Quoted supplier: #{pair[0] || 'none'} → #{pair[1] || 'none'}" : "Quoted supplier changed" ]
      end
      SASH_FIELDS.each do |field, label|
        next unless changes.include?(field)

        pair = m[field]
        out << [ "sash_values", p, pair.is_a?(Array) ? "#{label}: #{number(pair[0])} → #{number(pair[1])}" : "#{label} changed" ]
      end
      out.concat(feedback_changes(m, changes, p))
    end

    # The 25 Dec 2026 columns: the weight with its source, the supplier's price and the internal comment, before → after
    # (the controller logs them as text: "1.2 kg (shop.deere.com)", "12.5 USD").
    def feedback_changes(m, changes, p)
      out = []
      if changes.intersect?(%w[weight weight_unit weight_source weight_url])
        was, now = m["weight"]
        out << [ "weight", p, now.nil? ? "Weight removed (was #{was || 'none'})" : "Weight: #{was || 'none'} → #{now}" ]
      end
      if changes.intersect?(%w[supplier_price supplier_price_currency])
        was, now = m["supplier_price"]
        out << [ "supplier_price", p, now.nil? ? "Supplier price removed (was #{was || 'none'})" : "Supplier price: #{was || 'none'} → #{now}" ]
      end
      if changes.include?("internal_comment")
        was, now = m["internal_comment"]
        out << [ "internal_comment", p, now.nil? ? "Comment removed (was “#{was}”)" : "Comment: “#{now}”#{" (was “#{was}”)" if was}" ]
      end
      out
    end

    def online_price_text(m)
      was, now = m["online_price"]
      return "Online price changed" unless m["online_price"].is_a?(Array)
      return "Online price removed (was #{number(was)})" if now.nil?

      source = RfqLine::PRICE_SOURCES[m["price_source"]]
      price = "#{number(now)} #{m['price_currency']}".strip
      text = was.nil? || was == now ? "Online price: #{price}" : "Online price: #{number(was)} → #{price}"
      source ? "#{text} (#{source})" : text
    end

    def rfq_updated(m)
      changes = m["changes"].is_a?(Hash) ? m["changes"] : {}
      out = []
      if (pair = changes["part_category"])
        out << [ "rfq", nil, "Part category: #{pair[0].presence || 'none'} → #{pair[1].presence || 'none'}" ]
      end
      if (pair = changes["quote_submitted"])
        out << [ "rfq", nil, "Quote submitted: #{yes_no(pair[0])} → #{yes_no(pair[1])}" ]
      end
      out
    end

    # Archived; by the daily job, the parts still undecided got their decision then (Rfqs::Decisions.close_out): a line
    # each.
    def archived(log, m)
      auto = { "quote" => Array(m["auto_quote"]), "nq" => Array(m["auto_nq"]) }
      count = auto.values.sum(&:size)
      text = log.user_id || count.zero? ? "Archived: every part has Quote / NQ and the due date passed" : "Archived after the due date"
      [ [ "rfq", nil, text ] ] + auto.flat_map do |decision, quotes|
        quotes.map { |q| [ "decision", part(q, nil), "Quote / NQ: #{decision_label(decision)} (automatic: the due date passed undecided)" ] }
      end
    end

    def sync_change(m)
      p = part(m["quote_number"], m["part_number"])
      file = m["filename"]
      zip = m["from_zip"] ? " (from a zip)" : ""
      case m["change"]
      when "rfq_added" then [ [ "rfq", nil, "New RFQ in the JDSN list" ] ]
      when "rfq_listed_again" then [ [ "rfq", nil, "Listed in JDSN again" ] ]
      when "rfq_closed" then [ [ "rfq", nil, "No longer listed in JDSN (closed)" ] ]
      when "rfq_fields" then fields(m["fields"], RFQ_FIELDS).map { |text| [ "rfq", nil, text ] }
      when "due_date" then [ [ "due_date", nil, "Due date: #{day(m['from'])} → #{day(m['to'])}" ] ]
      when "part_added" then [ [ "part", p, "Part added to the RFQ in JDSN" ] ]
      when "part_listed_again" then [ [ "part", p, "Part listed on the RFQ again" ] ]
      when "part_removed" then [ [ "part", p, "Part no longer on the RFQ in JDSN" ] ]
      when "part_fields" then fields(m["fields"], PART_FIELDS).map { |text| [ "part_fields", p, text ] }
      when "drawing_new" then [ [ "drawing", p, "New drawing from JDSN: #{file}#{zip}" ] ]
      when "drawing_revised"
        [ [ "drawing", p, "Drawing changed in JDSN: #{file}#{zip}#{m['was_sanitised'] ? '; its sanitised copy was removed, sanitise it again' : ''}" ] ]
      when "drawing_removed" then [ [ "drawing", p, "Drawing no longer in JDSN, removed: #{file}" ] ]
      when "comment_posted" then [ [ "comment", p, "“No drawing” comment posted in JDSN" ] ]
      when "comment_failed" then [ [ "comment", p, "“No drawing” comment not posted: #{m['error']}" ] ]
      else []
      end
    end

    # "EAU: 1200 → 1500" per field of { field => [was, now] }.
    def fields(changes, labels)
      return [] unless changes.is_a?(Hash)

      changes.filter_map do |field, (was, now)|
        next unless labels.key?(field)

        "#{labels[field]}: #{field_value(field, was)} → #{field_value(field, now)}"
      end
    end

    def field_value(field, value)
      return "none" if value.blank?
      return DRAWING_STATUS.fetch(value, value) if field == "drawing_status"
      return day(value) if DATE_FIELDS.include?(field)

      value.to_s.match?(/\A-?\d+(\.\d+)?\z/) ? number(value) : value
    end

    # The part a row is about: the RFQ's quote line by quote number, else by Deere PN; its current SASH PN (else the one
    # the row recorded). nil when the row names no part.
    def part(quote_number, part_number, sash_pn = nil)
      return nil if quote_number.blank? && part_number.blank?

      line = @by_quote[quote_number.to_s] || @by_part[SashPartNumber.bare(part_number)]
      { quote_number: line&.quote_number || quote_number, part_number: line&.part_number || part_number,
        sash_pn: line&.sash_pn || (sash_pn.is_a?(String) ? sash_pn : nil) }
    end

    # The part of a drawing named by its file name (rows that recorded only the file).
    def drawing_part(filename)
      line = @by_drawing[filename.to_s]
      line && part(line.quote_number, line.part_number)
    end

    def decision_text(decision, was)
      now = decision_label(decision)
      was.nil? ? "Quote / NQ: #{now}" : "Quote / NQ: #{decision_label(was)} → #{now}"
    end

    def decision_label(value)
      { "quote" => "Quote", "nq" => "NQ" }.fetch(value.to_s, "not decided")
    end

    def letter(value)
      value.presence || "from the description"
    end

    def warnings(count)
      count.to_i.positive? ? " (#{count} warning#{'s' unless count.to_i == 1})" : ""
    end

    def yes_no(value)
      value ? "Yes" : "No"
    end

    # "123.0" → "123", "6.010" → "6.01"; blank → "none".
    def number(value)
      return "none" if value.blank?

      text = value.to_s
      text.include?(".") ? text.sub(/\.?0+\z/, "") : text
    end

    # "2027-01-19" → "19 Jan 2027".
    def day(value)
      return "none" if value.blank?

      Date.iso8601(value.to_s).strftime("%-d %b %Y")
    rescue Date::Error
      value.to_s
    end
  end
end
