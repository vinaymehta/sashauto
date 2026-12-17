module Orders
  # The orders that make up one part's Total ordered (Product summary → Info): one row per Qty Deere ordered on a PO line
  # (PO + PO Line + Part) for a ship date in one file, as much of it as still stands, with what was dispatched against it
  # and the balance, and a check against the Product summary. The rows always add up to the total: Qty Deere moved to
  # another ship date stays the row it came as (with the date it is on now), Qty it cut is taken off.
  #
  # Qty ordered of a ship date = what is open in Deere's latest file + what Deere received of it. Per business, each
  # completed upload in order, a PO line's open Qty (a row listed twice counts once, with its most Qty) is compared with
  # the previous file: a drop is goods received as far as Deere's receipts in that file (Cumulative Receipt Qty) or SASH
  # Inc invoices explain it (#file_orders); the rest Deere cut or moved to another ship date, so it is not ordered any more.
  # A manual order is added once. Dispatches (SASH India invoices and the dispatched orders list, as Dispatched counts
  # them; SASH Inc invoices for a line with neither) go to the line's orders by ship date (the one they are on now), earliest first.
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
      uploads = UploadBatch.completed.with_attached_file.where(business: businesses)
      uploads = uploads.where(version_number: ..@upload.version_number) if @upload
      @uploads = uploads.order(:business, :version_number).to_a
      @business_of = @uploads.to_h { |u| [ u.id, u.business ] }
      @rows = OrderRow.where(upload_batch_id: @uploads.map(&:id), part_number: @part).where.not(order_type: "Forecast")
                      .order(:upload_batch_id, :source_row_number).to_a
      @manual = @upload ? [] : ManualOrder.active.where(part_number: @part, business: businesses).where.not(order_type: "Forecast").to_a
      @line_of_key = @rows.to_h { |r| [ VendorOrderPlacement.order_key(r), [ @business_of[r.upload_batch_id], r.po_number, r.po_line_number ] ] }
      @manual.each { |m| @line_of_key[VendorOrderPlacement.order_key(m)] = [ m.business, "manual", m.id ] }

      orders = file_orders + manual_orders_rows
      orders.sort_by! { |o| [ o[:firm_date] || Date.new(1900), o[:ship_date] || Date.new(1900), o[:po_number].to_s, o[:po_line_number].to_s ] }
      ship(orders)
      { rows: orders.map { |o| serialize(o) }, total: total(orders), latest_files: latest_files, multiple_businesses: businesses.size > 1 }
    end

    private

    def current_view?
      @upload.nil?
    end

    def as_of_batch
      @upload
    end

    # The uploads' orders, per PO line and ship date, file by file. Per line:
    # - `deere`: what Deere has booked as received (its Cumulative Receipt Qty, never above what SASH dispatched or
    #   invoiced for the line). Open Qty that drops by less than was received was also added to (JXAR79463, 9 Dec 2026:
    #   150 received and a new schedule of 150 in the same file, open Qty unchanged).
    # - a drop Deere's receipts do not explain is covered by SASH Inc invoices dated up to the file (Deere may book them
    #   later: `used`, taken off its receipts when they come). A line Deere no longer lists was received as far as it was
    #   dispatched.
    def file_orders
      by_upload = @rows.group_by(&:upload_batch_id)
      orders = []
      @uploads.group_by(&:business).each do |business, uploads|
        state = {}
        uploads.each do |upload|
          listed = (by_upload[upload.id] || []).group_by { |r| [ business, r.po_number, r.po_line_number ] }
          (state.keys | listed.keys).each do |line|
            rows = listed[line] || []
            now = own_rows(rows)
            open = now.sum(0.to_d) { |r| r.qty.to_d }
            booked = [ now.map { |r| receipt_qty(r) }.max || 0.to_d, receipt_cap(line) ].min
            # First file of the line: what Deere received before is not counted again.
            st = state[line] ||= { open: 0.to_d, deere: booked, used: 0.to_d, dates: {} }

            # A line Deere no longer lists: received as far as it was dispatched, up to what was still open.
            booked = st[:deere] + [ [ receipt_cap(line) - st[:deere], 0.to_d ].max, st[:open] ].min unless listed.key?(line)
            got = [ booked - st[:deere], 0.to_d ].max
            st[:deere] += got
            confirmed = [ got, st[:used] ].min # receipts the invoices already explained
            st[:used] -= confirmed
            received = got - confirmed
            short = st[:open] - open - received # a drop not explained yet
            if short.positive?
              absorbed = [ short, [ inc_received(line, file_date(upload)) - st[:deere] - st[:used], 0.to_d ].max ].min
              st[:used] += absorbed
              received += absorbed
              short -= absorbed
            end
            update_dates(st[:dates], now, rows, received, [ short, 0.to_d ].max, upload)
            st[:open] = open
          end
        end
        state.each do |line, st|
          st[:dates].each { |day, o| o[:lots].each { |lot| orders << order(line, day, lot, o) } }
        end
      end
      orders
    end

    # One file's change of a line's ship dates (`dates`: ship date => { open:, received:, lots: }). `received`: goods Deere
    # received in it, taken off the dates that dropped, earliest first; `cut`: Qty Deere took away, off the latest dates
    # that lost Qty. What else a date lost moved to the dates that rose; the rest of their rise is newly ordered.
    # `lots`: the ordered Qty of a date by the file it came in ({ qty:, ship_date: (as it came), cut:, first:, set: }):
    # `first`: that file; `set`: the file that gave it its present Qty; `came`: Qty that moved to its date in that file
    # ({ qty:, rows: the rows it left }), to show how the date rose (+60 = 10 from row 368 + 10 from row 371 + 40 new).
    def update_dates(dates, now, rows, received, cut, upload)
      open = now.group_by(&:ship_date).transform_values { |list| list.sum(0.to_d) { |r| r.qty.to_d } }
      days = (dates.keys | open.keys).sort
      days.each { |day| dates[day] ||= { open: 0.to_d, received: 0.to_d, lots: [] } }
      before = days.to_h { |day| [ day, ordered(dates[day]) ] }
      rise = days.to_h { |day| [ day, (open[day] || 0.to_d) - dates[day][:open] ] }

      days.each do |day|
        take = [ [ -rise[day], 0.to_d ].max, received ].min
        dates[day][:received] += take
        received -= take
      end
      # Received and ordered again in the same file: on the date that rose most, else the earliest one open.
      if received.positive?
        day = days.max_by { |d| rise[d] }
        day = days.find { |d| dates[d][:open].positive? } || day unless rise[day].positive?
        dates[day][:received] += received
      end

      days.each { |day| dates[day][:open] = open[day] || 0.to_d }
      change = days.to_h { |day| [ day, ordered(dates[day]) - before[day] ] }
      file = ->(day) { file_rows_of(rows.select { |r| r.ship_date == day }, upload) }

      moved = []
      days.reverse_each do |day|
        next unless change[day].negative?

        lots = dates[day][:lots]
        taken = [ -change[day], cut ].min
        cut -= taken
        take_lots(lots, taken).each { |part| part[:of].merge!(cut: part[:of][:cut] + part[:qty], set: file.(day)) }
        moved.unshift(*take_lots(lots, -change[day] - taken).map { |part| part[:of].merge(qty: part[:qty], left: file.(day)[:rows]) })
        lots.reject! { |lot| lot[:qty].zero? }
      end
      days.each do |day|
        next unless change[day].positive?

        lots = dates[day][:lots]
        arrived = take_lots(moved, change[day]).map { |part| part[:of].merge(qty: part[:qty]) }
        moved.reject! { |lot| lot[:qty].zero? }
        came = arrived.map { |lot| { qty: lot[:qty], rows: lot.delete(:left) } }.sort_by { |c| c[:rows].first || 0 }
        lots.concat(arrived)
        added = change[day] - arrived.sum(0.to_d) { |lot| lot[:qty] }
        lots << { qty: added, ship_date: day, cut: 0.to_d, first: file.(day), set: file.(day), came: came } if added.positive?
      end
    end

    # Takes `qty` off the lots, the latest ordered first. => [{ of: lot, qty: taken }]
    def take_lots(lots, qty)
      lots.sort_by { |lot| lot[:first][:upload].version_number }.reverse.filter_map do |lot|
        take = [ lot[:qty], qty ].min
        next unless take.positive?

        lot[:qty] -= take
        qty -= take
        { of: lot, qty: take }
      end
    end

    def file_rows_of(rows, upload)
      { upload: upload, rows: rows.map(&:source_row_number).sort, row: rows.max_by { |r| r.qty.to_d } }
    end

    def ordered(order)
      order[:open] + order[:received]
    end

    # `day`: the ship date the lot is on now.
    def order(line, day, lot, date)
      first = lot[:first][:upload]
      { qty: lot[:qty], cut: lot[:cut], business: line[0], line: line, po_number: line[1], po_line_number: line[2],
        ship_date: lot[:ship_date], ship_date_now: day, firm_date: UploadBatch.completed_day(first.id) || file_date(first),
        price: lot[:first][:row] && unit_price(lot[:first][:row]), upload: lot[:set][:upload], file_rows: lot[:set][:rows], came: lot[:came] || [], manual: false }
    end

    def manual_orders_rows
      @manual.map do |m|
        { qty: m.qty.to_d, cut: 0.to_d, business: m.business, line: [ m.business, "manual", m.id ], po_number: m.po_number,
          po_line_number: m.po_line_number, ship_date: m.ship_date, ship_date_now: m.ship_date, firm_date: m.created_at.in_time_zone(AppConfig.ageing_time_zone).to_date,
          price: unit_price(m), upload: nil, file_rows: [], came: [], manual: true }
      end
    end

    # One row per order key in a file (a row listed twice: the one with the most Qty, the first when equal).
    def own_rows(rows)
      rows.group_by { |r| VendorOrderPlacement.order_key(r) }.values.map { |same| same.max_by { |r| r.qty.to_d } }
    end

    # Deere's Cumulative Receipt Qty of a row's PO line (blank: 0).
    def receipt_qty(row)
      number(row.source_data&.dig("Cumulative Receipt Qty")) || 0.to_d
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
          @line_of_key.key?(d.order_key) ? [ [ @line_of_key[d.order_key], { date: d.delivered_on, invoice: d.invoice_number, kind: "india", qty: qty_of[d.order_key].to_d } ] ] : []
        else
          lines.filter_map do |l|
            next unless @line_of_key.key?(l["order_key"]) && !india_numbers.include?(l["invoice"])

            qty = l["qty"].present? ? BigDecimal(l["qty"].to_s) : qty_of[l["order_key"]].to_d
            # The invoice's own date: the mark's is its latest invoice's, which would put the earlier ones out of order.
            day = (Date.iso8601(l["date"].to_s) rescue nil) || d.delivered_on
            [ @line_of_key[l["order_key"]], { date: day, invoice: l["invoice"].presence || d.invoice_number, kind: "india", qty: qty } ]
          end
        end
      end
    end

    # Each line's dispatches to its orders, earliest ship date first; more than was ordered stays on its last order.
    def ship(orders)
      orders.each { |o| o.merge!(shipped: 0.to_d, invoices: []) }
      orders.group_by { |o| o[:line] }.each do |line, list|
        list = list.sort_by.with_index { |o, i| [ o[:ship_date_now] || Date.new(1900), i ] }
        index = 0
        dispatches[line].to_a.each do |move|
          left = move[:qty]
          while left.positive?
            o = list[index]
            last = index == list.size - 1
            take = last ? left : [ o[:qty] - o[:shipped], left ].min
            if take.positive?
              o[:shipped] += take
              o[:invoices] << { invoice: move[:invoice], kind: move[:kind], date: move[:date], qty: take }
              left -= take
            end
            index += 1 if left.positive? && !last
          end
        end
      end
    end

    def serialize(o)
      { business: o[:business], po_number: o[:po_number], po_line_number: o[:manual] ? nil : o[:po_line_number],
        ship_date: o[:ship_date], ship_date_now: o[:ship_date_now], firm_date: o[:firm_date], price: o[:price]&.to_s("F"),
        qty: Serializers.qty(o[:qty]), cut: Serializers.qty(o[:cut]), shipped: Serializers.qty(o[:shipped]), balance: Serializers.qty(o[:qty] - o[:shipped]),
        # One entry per invoice (several moves of one invoice, e.g. its rows on the dispatched orders list, added up), with
        # its uploaded file to open (file_id nil: not uploaded, or uploaded without its file).
        invoices: o[:invoices].group_by { |i| [ i[:kind], i[:invoice] ] }.map do |(kind, number), list|
          file = invoice_files[[ kind, number ]]
          { invoice: number, date: list.filter_map { |i| i[:date] }.min, qty: Serializers.qty(list.sum(0.to_d) { |i| i[:qty] }),
            file_id: file&.first, file_name: file&.last }
        end,
        file_date: o[:upload] && file_date(o[:upload]), **file_ref(o[:upload]), file_rows: o[:file_rows],
        came: o[:came].map { |c| { qty: Serializers.qty(c[:qty]), rows: c[:rows] } },
        manual: o[:manual] }
    end

    # [kind, invoice number] => [id, file name] of the active uploaded invoices with their file stored.
    def invoice_files
      @invoice_files ||= Invoice.active.joins(:file_attachment).pluck(:kind, :invoice_number, :id, :original_filename)
                                .to_h { |kind, number, id, name| [ [ kind, number ], [ id, name ] ] }
    end

    # The exact file the row numbers are of (one day can have several, with the same orders in other rows): its name,
    # and the upload to view it from (nil: the file itself is not stored).
    def file_ref(upload)
      { file_name: upload&.original_filename, file_upload_id: upload&.file&.attached? ? upload.id : nil }
    end

    # Totals of the orders against the Product summary's Total ordered and Dispatched (the current order data).
    # A charge (freight, Product.charge_parts) has no pieces in the Product summary: nothing to check against (`charge`).
    def total(orders)
      qty = orders.sum(0.to_d) { |o| o[:qty] }
      shipped = orders.sum(0.to_d) { |o| o[:shipped] }
      charge = Product.charge_parts([ @part ]).any?
      app = charge ? { ordered: nil, dispatched: nil } : summary_totals
      { qty: Serializers.qty(qty), shipped: Serializers.qty(shipped), balance: Serializers.qty(qty - shipped),
        ordered: Serializers.qty(app[:ordered]), dispatched: Serializers.qty(app[:dispatched]),
        charge: charge, matches: !charge && qty == app[:ordered] && shipped == app[:dispatched] }
    end

    def summary_totals
      batches = @upload ? [ @upload ] : businesses.filter_map { |b| UploadBatch.latest_completed(b) }
      load_combined_orders(Orders::Combiner.for_batches(batches.map(&:id)))
      lines = summary_lines(dataset(batches, kept: true).where(part_number: @part).to_a).reject { |l| l[:charge] }
      { ordered: lines.sum(0.to_d) { |l| l[:ordered] }, dispatched: lines.sum(0.to_d) { |l| l[:shipped] } }
    end

    # Each business's latest file: its date and name, the part's rows with Qty and their open Qty.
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
