module Orders
  # The Qty history of one part (Product summary → Info): every change Deere made to the Firm / Order Qty of each PO
  # line, file by file and ship date by ship date (Qty added, moved to another ship date, received by Deere or removed
  # by Deere), what was dispatched against it and the balance, with a check against the Product summary.
  #
  # Per business, each completed upload in order, a PO line's open Qty (the sum of its rows' Qty; a row listed twice
  # counts once, with its most Qty) is compared with the previous file:
  # - a rise is Qty added;
  # - a drop is Deere receiving goods as far as its receipts in that file (Cumulative Receipt Qty) or SASH Inc invoices
  #   explain it, the rest is Qty Deere removed; receipts beyond the drop are Qty added (#file_events).
  # Each file's change of a line is then shown per ship date (#row_events): drops are received first (earliest ship
  # date first), then moved to the ship dates that rose in the same file, the rest removed; rises are added.
  # A manual order is added once. Dispatches (SASH India invoices and the dispatched orders list, as Dispatched counts
  # them; SASH Inc invoices for a line with neither) go to the line's added Qty first in, first out (Qty moved in from
  # another ship date was added before: it takes none).
  # Each invoice of an order's route is a row of its own too (#steps): sent from India (each SASH India invoice) and sent
  # to Deere (each SASH Inc invoice); received by Deere stays Deere's own row (a drop in its file). Rows go by date (#by_date).
  #
  #   Orders::PartLedger.call(part: "AB12345", businesses: %w[dtp])
  #   Orders::PartLedger.call(part: "AB12345", businesses: %w[dtp], upload: batch) # up to an earlier version
  #   # => { rows: [...], total: {...}, latest_files: [...], multiple_businesses: false }
  class PartLedger
    include LineFigures

    attr_reader :businesses

    # `upload`: an earlier upload shown instead of the current data (Orders page Version): its business's files up to
    # it, checked against that upload's Product summary (no manual orders, as the Orders page shows it).
    def self.call(part:, businesses:, upload: nil)
      new(part, businesses, upload).call
    end

    def initialize(part, businesses, upload = nil)
      @part = part
      @upload = upload
      @businesses = upload ? [ upload.business ] : Array(businesses)
    end

    def call
      uploads = UploadBatch.completed.where(business: businesses)
      uploads = uploads.where(version_number: ..@upload.version_number) if @upload
      @uploads = uploads.order(:business, :version_number).to_a
      @business_of = @uploads.to_h { |u| [ u.id, u.business ] }
      @rows = OrderRow.where(upload_batch_id: @uploads.map(&:id), part_number: @part).where.not(order_type: "Forecast")
                      .order(:upload_batch_id, :source_row_number).to_a
      @manual = @upload ? [] : ManualOrder.active.where(part_number: @part, business: businesses).where.not(order_type: "Forecast").to_a
      @line_of_key = @rows.to_h { |r| [ VendorOrderPlacement.order_key(r), [ @business_of[r.upload_batch_id], r.po_number, r.po_line_number ] ] }
      @manual.each { |m| @line_of_key[VendorOrderPlacement.order_key(m)] = [ m.business, "manual", m.id ] }

      events = file_events + manual_events
      ship(events)
      settle_receipts(events)
      rows = by_date(events + steps(events))
      { rows: rows.map { |e| serialize(e) }, total: total(events), latest_files: latest_files, multiple_businesses: businesses.size > 1 }
    end

    private

    def current_view?
      @upload.nil?
    end

    def as_of_batch
      @upload
    end

    # Added / removed Qty of the uploads' PO lines, file by file. Per line:
    # - `deere`: what Deere has booked as received (its Cumulative Receipt Qty, never above what SASH dispatched or
    #   invoiced for the line). Receipts Deere books in a file explain that file's drop in open Qty exactly; open Qty
    #   that drops by less than was received was also added to (JXAR79463, 9 Dec 2026: 150 received and a new schedule
    #   of 150 in the same file, open Qty unchanged).
    # - a drop Deere's receipts do not explain is covered by SASH Inc invoices dated up to the file (Deere may book them
    #   later: `used`, taken off its receipts when they come); the rest is Qty Deere removed. A line Deere no longer
    #   lists was received as far as it was dispatched.
    def file_events
      by_upload = @rows.group_by(&:upload_batch_id)
      events = []
      @uploads.group_by(&:business).each do |business, uploads|
        state = {}
        uploads.each do |upload|
          date = file_date(upload)
          listed = (by_upload[upload.id] || []).group_by { |r| [ business, r.po_number, r.po_line_number ] }
          (state.keys | listed.keys).each do |line|
            now = own_rows(listed[line] || [])
            open = now.values.sum(0.to_d) { |r| r.qty.to_d }
            booked = [ now.values.map { |r| receipt_qty(r) }.max || 0.to_d, receipt_cap(line) ].min
            st = state[line]
            if st.nil?
              # First file of the line: all its Qty is added; what Deere received before is not counted again.
              state[line] = { open: open, deere: booked, used: 0.to_d, rows: now }
              events.concat(row_events(now, {}, listed[line], upload, date, line, 0.to_d, 0.to_d, events.size))
              next
            end

            # A line Deere no longer lists: received as far as it was dispatched, up to what was still open.
            booked = st[:deere] + [ [ receipt_cap(line) - st[:deere], 0.to_d ].max, st[:open] ].min unless listed.key?(line)
            got = [ booked - st[:deere], 0.to_d ].max
            st[:deere] += got
            confirmed = [ got, st[:used] ].min # receipts the invoices already explained
            st[:used] -= confirmed
            received = got - confirmed # received in this file, not yet shown
            change = open - st[:open] + received
            absorbed = 0.to_d
            if change.negative?
              pool = [ inc_received(line, date) - st[:deere] - st[:used], 0.to_d ].max
              absorbed = [ -change, pool ].min
              st[:used] += absorbed
              received += absorbed
            end
            events.concat(row_events(now, st[:rows], listed[line], upload, date, line, received, absorbed, events.size))
            st[:open] = open
            st[:rows] = now
          end
        end
      end
      events
    end

    def manual_events
      @manual.map do |m|
        { kind: :added, qty: m.qty.to_d, business: m.business, line: [ m.business, "manual", m.id ], key: VendorOrderPlacement.order_key(m), po_number: m.po_number,
          po_line_number: m.po_line_number, ship_date: m.ship_date, firm_date: m.created_at.in_time_zone(AppConfig.ageing_time_zone).to_date,
          price: unit_price(m), file: nil, upload: nil, file_rows: [], manual: true, moved_in: 0.to_d, moved_dates: [], seq: 1_000_000 + m.id }
      end
    end

    # One row per order key in a file (a row listed twice: the one with the most Qty, the first when equal).
    def own_rows(rows)
      rows.group_by { |r| VendorOrderPlacement.order_key(r) }.transform_values { |same| same.max_by { |r| r.qty.to_d } }
    end

    # One file's change of a line, ship date by ship date. `now` / `was`: the line's rows in this file and the previous
    # one (#own_rows); `listed`: all its rows in this file; `received`: the Qty Deere received in this file, `by_invoices`
    # the part of it only SASH Inc invoices explain (#file_events).
    # Drops (earliest ship date first) are received, then moved to the ship dates that rose, the rest removed by Deere;
    # rises are added (`moved_in`: the part moved from a dropped ship date). Receipts beyond the drops: Deere received
    # and added the same Qty (a received and an added line on the line's largest row).
    def row_events(now, was, listed, upload, date, line, received, by_invoices, seq)
      diffs = (now.keys | was.keys).filter_map do |key|
        diff = (now[key]&.qty).to_d - (was[key]&.qty).to_d
        [ key, now[key] || was[key], diff ] unless diff.zero?
      end.sort_by { |_, r, _| [ r.ship_date || Date.new(1900), r.source_row_number ] }
      drops = diffs.select { |*, d| d.negative? }
      rises = diffs.select { |*, d| d.positive? }
      dropped = drops.sum(0.to_d) { |*, d| -d }
      to_receive = [ received, dropped ].min
      to_move = [ dropped - to_receive, rises.sum(0.to_d) { |*, d| d } ].min
      move_in = to_move
      moved_from = []
      out = []

      drops.each do |key, row, d|
        left = -d
        [ [ :received, to_receive ], [ :moved, to_move ] ].each do |kind, room|
          take = [ left, room ].min
          next unless take.positive?

          out << line_event(kind, -take, key, row, listed, upload, date, line)
          moved_from << row.ship_date if kind == :moved
          left -= take
          kind == :received ? to_receive -= take : to_move -= take
        end
        out << line_event(:removed, -left, key, row, listed, upload, date, line) if left.positive?
      end
      moved_to = []
      rises.each do |key, row, d|
        e = line_event(:added, d, key, row, listed, upload, date, line)
        e[:moved_in] = [ d, move_in ].min
        move_in -= e[:moved_in]
        if e[:moved_in].positive?
          e[:moved_dates] = moved_from.uniq
          moved_to << row.ship_date
        end
        out << e
      end
      out.each { |e| e[:moved_dates] = moved_to.uniq if e[:kind] == :moved }

      extra = received - [ received, dropped ].min
      if extra.positive?
        key, row = now.max_by { |_, r| r.qty.to_d } || was.max_by { |_, r| r.qty.to_d }
        out << line_event(:received, -extra, key, row, listed, upload, date, line)
        out << line_event(:added, extra, key, row, listed, upload, date, line)
      end
      receipt = receipt_of(now.values.presence || was.values) if received > by_invoices
      out = out.each_with_index.sort_by { |e, i| [ e[:ship_date] || Date.new(1900), i ] }.map(&:first) # by ship date
      out.each_with_index do |e, i|
        if e[:kind] == :received
          e[:receipt] = receipt
          e[:by_invoices] = by_invoices.positive?
        end
        e[:seq] = seq + i
      end
    end

    def line_event(kind, qty, key, row, listed, upload, date, line)
      { kind: kind, qty: qty, business: line[0], line: line, key: key, po_number: line[1], po_line_number: line[2],
        ship_date: row.ship_date, firm_date: UploadBatch.completed_day(upload.id) || date, price: unit_price(row),
        file: date, upload: upload, file_rows: Array(listed).select { |r| VendorOrderPlacement.order_key(r) == key }.map(&:source_row_number).sort,
        manual: false, moved_in: 0.to_d, moved_dates: [] }
    end

    # Deere's last receipt on a line ({ qty:, date: }; nil when it lists none).
    def receipt_of(rows)
      row = rows.select(&:last_receipt_date).max_by(&:last_receipt_date)
      row && { qty: row.last_receipt_qty, date: row.last_receipt_date }
    end

    # Deere's Cumulative Receipt Qty of a row's PO line (blank: 0), without what Deere counted twice
    # (Orders::ReceiptCorrections).
    def receipt_qty(row)
      ReceiptCorrections.call(number(row.source_data&.dig("Cumulative Receipt Qty")) || 0.to_d, business: @business_of[row.upload_batch_id],
                              po_number: row.po_number, part_number: row.part_number, po_line_number: row.po_line_number,
                              last_receipt: row.last_receipt_date)
    end

    def unit_price(row)
      price = number(row.source_data&.dig("Unit Price"))
      price && price / 100
    end

    def number(value)
      text = value.to_s.delete(",").strip
      text.match?(/\A\d+(\.\d+)?\z/) ? BigDecimal(text) : nil
    end

    # Date of Deere's file: from its name ("13.03.2026 - DTP.xlsx", "SupplierRequirements_DTP_07-11-26_08-01.xlsx"),
    # else the day it was uploaded.
    def file_date(upload)
      name = upload.original_filename.to_s
      if (m = name.match(/(\d{2})\.(\d{2})\.(\d{4})/))
        Date.new(m[3].to_i, m[2].to_i, m[1].to_i)
      elsif (m = name.match(/_(\d{2})-(\d{2})-(\d{2})_/))
        Date.new(2000 + m[3].to_i, m[2].to_i, m[1].to_i)
      end
    rescue Date::Error
      nil
    end

    # [order key, kind, invoice number, invoice date, qty] of the part's active invoice allocations on our lines.
    def allocations
      @allocations ||= InvoiceAllocation.active.where(part_number: @part).then { |q| as_of ? q.where(invoices: { invoice_date: ..as_of }) : q }
                                        .order("invoices.invoice_date", "invoices.id", :id)
                                        .pluck(:order_key, "invoices.kind", "invoices.invoice_number", "invoices.invoice_date", :qty)
                                        .select { |key, *| @line_of_key.key?(key) }
    end

    # SASH Inc invoice Qty of a line dated up to `date`.
    def inc_received(line, date)
      return 0.to_d unless date

      allocations.select { |key, kind, _, day, _| kind == "inc" && day <= date && @line_of_key[key] == line }.sum(0.to_d) { |*, qty| qty }
    end

    def dispatched_total(line)
      dispatches[line].to_a.sum(0.to_d) { |d| d[:qty] }
    end

    # The most Deere can have received on a line: what was dispatched or invoiced to Deere for it, all dates.
    def receipt_cap(line)
      @receipt_cap ||= {}
      @receipt_cap[line] ||= [ dispatched_total(line), inc_received(line, Date.new(9999)) ].max
    end

    # Line => dispatches in date order ({ date:, invoice:, kind:, qty: }; kind: the invoice's, the list's are India's): SASH India invoices and the dispatched orders list
    # (#listed_qty: list lines of an uploaded SASH India invoice left out); SASH Inc invoices for a line with neither.
    def dispatches
      @dispatches ||= begin
        moves = Hash.new { |h, k| h[k] = [] }
        allocations.each do |key, kind, number, day, qty|
          moves[@line_of_key[key]] << { date: day, invoice: number, kind: kind, qty: qty } if kind == "india"
        end
        list_moves.each { |line, move| moves[line] << move }
        allocations.group_by { |key, *| @line_of_key[key] }.each do |line, list|
          next if moves.key?(line)

          list.each { |_, kind, number, day, qty| moves[line] << { date: day, invoice: number, kind: kind, qty: qty } if kind == "inc" }
        end
        moves.transform_values { |list| list.sort_by { |m| m[:date] || Date.new(1900) } }
      end
    end

    # [line, move] of the Qty sent on Dispatched marks naming our order keys.
    def list_moves
      keys = @line_of_key.keys
      return [] if keys.empty?

      qty_of = @rows.each_with_object({}) { |r, h| h[VendorOrderPlacement.order_key(r)] = r.qty.to_d } # latest file's Qty
      @manual.each { |m| qty_of[VendorOrderPlacement.order_key(m)] = m.qty.to_d }
      active_marks.where(kind: "dispatched")
                  .where("order_key IN (:keys) OR EXISTS (SELECT 1 FROM jsonb_array_elements(invoice_lines) l WHERE l->>'order_key' IN (:keys))", keys: keys)
                  .flat_map do |d|
        lines = Array(d.invoice_lines)
        if lines.empty?
          @line_of_key.key?(d.order_key) ? [ [ @line_of_key[d.order_key], { date: d.delivered_on, invoice: d.invoice_number, kind: "india", qty: qty_of[d.order_key].to_d, from_list: true } ] ] : []
        else
          lines.filter_map do |l|
            next unless @line_of_key.key?(l["order_key"]) && !india_numbers.include?(l["invoice"])

            qty = l["qty"].present? ? BigDecimal(l["qty"].to_s) : qty_of[l["order_key"]].to_d
            # The invoice's own date: the mark's is its latest invoice's, which would put the earlier ones out of order.
            day = (Date.iso8601(l["date"].to_s) rescue nil) || d.delivered_on
            [ @line_of_key[l["order_key"]], { date: day, invoice: l["invoice"].presence || d.invoice_number, kind: "india", qty: qty, from_list: true } ]
          end
        end
      end
    end

    # Each line's dispatches to its added Qty, first in first out (less Qty moved in from another ship date, added
    # before); more than was added stays on its last added row. A line sent from India also gets its SASH Inc invoices
    # the same way, shown with the India ones (invoiced to Deere: not counted in Shipped again).
    def ship(events)
      events.each do |e|
        e[:shipped] = 0.to_d
        e[:invoices] = []
      end
      events.group_by { |e| e[:line] }.each do |line, list|
        added = list.select { |e| e[:kind] == :added }.sort_by { |e| e[:seq] }
        next if added.empty?

        moves = dispatches[line].to_a
        fifo(added, moves, :shipped)
        fifo(added, inc_moves(line), :inc_taken) if moves.any? { |m| m[:kind] == "india" }
      end
    end

    # Spreads `moves` over the added rows first in, first out, counting what each row took in e[field].
    def fifo(added, moves, field)
      added.each { |e| e[field] ||= 0.to_d }
      index = 0
      moves.each do |move|
        left = move[:qty]
        while left.positive?
          e = added[index]
          room = e[:qty] - e[:moved_in] - e[field]
          take = index == added.size - 1 ? left : [ room, left ].min
          if take.positive?
            e[field] += take
            e[:invoices] << move.merge(qty: take)
            left -= take
          end
          index += 1 if left.positive? && index < added.size - 1
        end
      end
    end

    # Route order of the rows of one day.
    STEP_RANK = { added: 0, sent_india: 1, sent_deere: 2, received: 3, moved: 4, removed: 5 }.freeze

    # The rows by date (the Date column), oldest first; on one day by ship date, then route order: ordered by Deere,
    # sent from India, sent to Deere, received by Deere, moved or removed.
    def by_date(rows)
      rows.sort_by { |e| [ e[:firm_date] || Date.new(1900), e[:ship_date] || Date.new(1900), STEP_RANK.fetch(e[:kind], 9), e[:seq] ] }
    end

    # The route of the added rows as rows of their own, dated: each invoice their dispatches took (#ship): sent from India
    # (`sent_india`, SASH India invoices and the dispatched orders list) and sent to Deere (`sent_deere`, SASH Inc
    # invoices). One row per invoice: the Qty it sent that day over all the part's orders of a business (the order's
    # ship date and PO only when it sent one). Sent to Deere takes its Qty off (negative, in the totals' Qty, #total);
    # sent from India is not counted.
    def steps(events)
      moves = events.select { |e| e[:kind] == :added }.flat_map do |e|
        e[:invoices].map { |i| i.merge(e.slice(:business, :po_number, :po_line_number, :ship_date, :manual, :seq)) }
      end
      moves.group_by { |m| [ m[:business], m[:kind], m[:invoice] ] }.map do |(business, kind, _), list|
        first = list.min_by { |m| m[:seq] }
        same = ->(field) { list.map { |m| m[field] }.uniq.one? ? first[field] : nil }
        { business: business, kind: kind == "inc" ? :sent_deere : :sent_india, step: kind == "inc" ? 4 : 2, seq: first[:seq],
          po_number: same.(:po_number), po_line_number: same.(:po_line_number), ship_date: same.(:ship_date), manual: list.all? { |m| m[:manual] },
          qty: list.sum(0.to_d) { |m| m[:qty] } * (kind == "inc" ? -1 : 1), firm_date: list.filter_map { |m| m[:date] }.min, invoices: list.map { |m| m.slice(:date, :invoice, :kind, :qty, :from_list) },
          price: nil, file: nil, upload: nil, file_rows: [], moved_in: 0.to_d, moved_dates: [], shipped: 0.to_d }
      end
    end

    # Received by Deere was already taken off at Sent to Deere: each line's received rows (oldest first) take the line's
    # SASH Inc invoices (oldest first). `sent_refs`: the invoices that cover the row ({ invoice:, date:, qty: });
    # `deducted`: the part no invoice covers (negative), still taken off on the received row itself.
    def settle_receipts(events)
      pools = events.select { |e| e[:kind] == :added }.group_by { |e| e[:line] }.transform_values do |rows|
        rows.flat_map { |e| e[:invoices].select { |i| i[:kind] == "inc" } }.sort_by { |i| i[:date] || Date.new(1900) }
            .map { |i| { invoice: i[:invoice], date: i[:date], left: i[:qty] } }
      end
      events.select { |e| e[:kind] == :received }.sort_by { |e| [ e[:firm_date] || Date.new(1900), e[:seq] ] }.each do |e|
        left = -e[:qty]
        refs = Hash.new(0.to_d)
        pools[e[:line]].to_a.each do |pool|
          take = [ pool[:left], left ].min
          next unless take.positive?

          pool[:left] -= take
          left -= take
          refs[[ pool[:invoice], pool[:date] ]] += take
        end
        e[:deducted] = -left
        e[:sent_refs] = refs.map { |(number, day), qty| { invoice: number, date: day, qty: Serializers.qty(qty) } }
      end
    end

    # SASH Inc invoices of a line in date order ({ date:, invoice:, kind:, qty: }).
    def inc_moves(line)
      allocations.select { |key, kind, *| kind == "inc" && @line_of_key[key] == line }
                 .map { |_, kind, number, day, qty| { date: day, invoice: number, kind: kind, qty: qty } }
    end

    def serialize(e)
      { kind: e[:kind].to_s, business: e[:business], po_number: e[:po_number], po_line_number: e[:manual] ? nil : e[:po_line_number],
        ship_date: e[:ship_date], firm_date: e[:firm_date], price: e[:price]&.to_s("F"),
        qty: e[:qty] && Serializers.qty(e[:qty]), shipped: Serializers.qty(e[:shipped]), balance: balance(e) && Serializers.qty(balance(e)),
        moved_in: Serializers.qty(e[:moved_in]), moved_dates: e[:moved_dates],
        receipt: e[:receipt] && { qty: Serializers.qty(e[:receipt][:qty]), date: e[:receipt][:date] }, by_invoices: !!e[:by_invoices],
        deducted: e[:deducted] && Serializers.qty(e[:deducted]), sent_refs: e[:sent_refs] || [],
        invoices: %w[india inc].flat_map { |kind| invoice_list(e[:invoices], kind).map { |i| i.merge(kind: kind) } },
        file_date: e[:file], **file_ref(e[:upload]), file_rows: e[:file_rows], manual: e[:manual] }
    end

    # One entry per invoice of a kind ("india" / "inc"; several moves of one invoice, e.g. its rows on the dispatched
    # orders list, added up): its date, Qty and uploaded file to open (file_id nil: not uploaded, or uploaded without its
    # file); `from_list`: an India invoice from the dispatched orders list (opens the list made again, Orders::DispatchSheet).
    def invoice_list(moves, kind)
      moves.select { |i| i[:kind] == kind }.group_by { |i| i[:invoice] }.map do |number, list|
        file = invoice_files[[ kind, number ]]
        { invoice: number, date: list.filter_map { |i| i[:date] }.min, qty: Serializers.qty(list.sum(0.to_d) { |i| i[:qty] }),
          file_id: file&.first, file_name: file&.last, from_list: list.any? { |i| i[:from_list] } }
      end.sort_by { |i| [ i[:date] || Date.new(1900), i[:invoice].to_s ] }
    end

    def kind_qty(moves, kind)
      moves.select { |i| i[:kind] == kind }.sum(0.to_d) { |i| i[:qty] }
    end

    # [kind, invoice number] => [id, file name] of the active uploaded invoices with their file stored.
    def invoice_files
      @invoice_files ||= Invoice.active.joins(:file_attachment).pluck(:kind, :invoice_number, :id, :original_filename)
                                .to_h { |kind, number, id, name| [ [ kind, number ], [ id, name ] ] }
    end

    # The exact file the row numbers are of (one day can have several): its name, and its upload when the file is stored,
    # to open it in the Excel viewer at these rows.
    def file_ref(upload)
      { file_name: upload&.original_filename, file_upload_id: upload&.file&.attached? ? upload.id : nil }
    end

    # Still to dispatch of a line: added Qty less moved in and shipped; removed Qty is negative; none for moved (the Qty
    # stays on the line) and received lines (delivered).
    def balance(e)
      case e[:kind]
      when :added then e[:qty] - e[:moved_in] - e[:shipped]
      when :removed then e[:qty] - e[:shipped]
      end
    end

    # Totals of the history against the Product summary's Total ordered and Dispatched (the current order data).
    # A charge (freight, Product.charge_parts) has no pieces in the Product summary: nothing to check against (`charge`).
    # `ordered_qty`: added − moved − removed (received Qty is delivered, still ordered), checked against Total ordered.
    # `qty`: the Quantity column's total, ordered less what was sent to Deere (SASH Inc invoices) and what Deere received
    # beyond them (`received_unsent`). `india` / `inc`: Qty sent from India and sent to Deere on the rows' invoices.
    def total(events)
      ordered = events.reject { |e| e[:kind] == :received }.sum(0.to_d) { |e| e[:qty] }
      inc = events.sum(0.to_d) { |e| kind_qty(e[:invoices], "inc") }
      unsent = -events.select { |e| e[:kind] == :received }.sum(0.to_d) { |e| e[:deducted] || e[:qty] }
      shipped = events.sum(0.to_d) { |e| e[:shipped] }
      charge = Product.charge_parts([ @part ]).any?
      app = charge ? { ordered: nil, dispatched: nil } : summary_totals
      { qty: Serializers.qty(ordered - inc - unsent), ordered_qty: Serializers.qty(ordered), shipped: Serializers.qty(shipped),
        balance: Serializers.qty(ordered - shipped), ordered: Serializers.qty(app[:ordered]), dispatched: Serializers.qty(app[:dispatched]),
        removed: Serializers.qty(-events.select { |e| e[:kind] == :removed }.sum(0.to_d) { |e| e[:qty] }),
        received: Serializers.qty(-events.select { |e| e[:kind] == :received }.sum(0.to_d) { |e| e[:qty] }),
        received_unsent: Serializers.qty(unsent),
        india: Serializers.qty(events.sum(0.to_d) { |e| kind_qty(e[:invoices], "india") }),
        inc: Serializers.qty(inc),
        charge: charge, matches: !charge && ordered == app[:ordered] && shipped == app[:dispatched] }
    end

    def summary_totals
      batches = summary_batches
      load_combined_orders(Orders::Combiner.for_batches(batches.map(&:id)))
      lines = summary_lines(dataset(batches, kept: true).where(part_number: @part).to_a).reject { |l| l[:charge] }
      { ordered: lines.sum(0.to_d) { |l| l[:ordered] }, dispatched: lines.sum(0.to_d) { |l| l[:shipped] } }
    end

    # The uploads the Product summary reads: the earlier one shown, else each business's latest.
    def summary_batches
      @summary_batches ||= @upload ? [ @upload ] : businesses.filter_map { |b| UploadBatch.latest_completed(b) }
    end

    # Each business's latest file: its date, the part's rows with Qty and their open Qty.
    def latest_files
      businesses.filter_map do |business|
        upload = @upload || UploadBatch.latest_completed(business)
        next unless upload

        rows = @rows.select { |r| r.upload_batch_id == upload.id && r.qty.to_d.positive? }
        { business: business, file_date: file_date(upload) || UploadBatch.completed_day(upload.id), **file_ref(upload),
          rows: rows.map(&:source_row_number).sort, open: Serializers.qty(rows.sum(0.to_d) { |r| r.qty.to_d }) }
      end
    end
  end
end
