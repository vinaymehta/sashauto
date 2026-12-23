module Rfqs
  # "Send to suppliers" (client feedback 22 Dec 2026, point 11): the RFQ's parts chosen per supplier go to each supplier
  # as ONE email with only that supplier's parts (RfqSupplierMailer): the SASH PN, the part category, the annual quantity
  # (EAU) and the part's sanitised drawings attached (named <SASH PN>_<rev>.pdf, as in the Supplier pack). Never a Deere PN, Deere
  # description, the Deere RFQ number, the Deere plant (RfqLine#unit, e.g. "DY00 - PDC - Milan (US)": never sent), a Deere
  # original or a JD standard.
  #
  # Refused as a whole (#problems) when a supplier has no email, a part is NQ or has no sanitised drawing, the Supplier
  # pack check fails for the parts (Rfqs::SupplierPack: SASH PN missing or a Deere number, a stale drawing) or the email's
  # content would carry a Deere number or name (.content_problems). Every part sent is recorded (RfqSupplierSend).
  #
  #   send = Rfqs::SupplierSend.new(rfq, [{ vendor_id: 3, line_ids: [11, 12] }], user: current_user)
  #   send.batches    # => [{ vendor:, recipients:, parts: [{ line:, category:, files: [[drawing, name], …] }] }]
  #   send.problems   # => [] or ["…"]
  #   send.call       # => the RfqSupplierSend records made (the emails queued); Blocked when #problems
  class SupplierSend
    class Blocked < StandardError
      attr_reader :problems

      def initialize(problems)
        @problems = problems
        super("Not sent: #{problems.join(' ')}")
      end
    end

    MAX_VENDORS = 30
    # Words an email to a supplier never holds.
    FORBIDDEN_WORDS = /DEERE|JOHN\s*DEERE|JDSN/i

    # Why these texts (what the email shows) cannot go to a supplier for the Deere part `line`: its Deere PN (or its
    # digits), "Deere", the RFQ number; and the SASH PN check (SashPartNumber).
    def self.content_problems(line, texts)
      label = "Quote #{line.quote_number} (#{line.part_number})"
      list = []
      why = SashPartNumber.problem(line.sash_pn, line.part_number)
      list << "#{label}: #{why}." if why
      own = SashPartNumber.bare(line.part_number)
      core = own.delete_prefix("JX")
      rfq_number = SashPartNumber.bare(line.rfq.rfq_number)
      texts.compact.map(&:to_s).each do |text|
        bare = SashPartNumber.bare(text)
        if own.present? && (bare.include?(own) || (core.length >= 4 && bare.include?(core)))
          list << "#{label}: \"#{text}\" carries the Deere part number."
        elsif text.match?(FORBIDDEN_WORDS)
          list << "#{label}: \"#{text}\" names Deere."
        elsif rfq_number.length >= 4 && bare.include?(rfq_number)
          list << "#{label}: \"#{text}\" carries the Deere RFQ number."
        end
      end
      list.uniq
    end

    # The part category shown to the supplier: the commodity name of the part's letter (e.g. Hardware), or the RFQ's
    # Part category.
    def self.category(line, names = RfqCommodity.pluck(:letter, :name).to_h)
      names[line.commodity_letter].presence || line.rfq.part_category.presence
    end

    def initialize(rfq, picks, user:)
      @rfq = rfq
      @user = user
      @picks = Array(picks).filter_map do |pick|
        vendor_id = pick[:vendor_id].to_i
        ids = Array(pick[:line_ids]).map(&:to_i).uniq
        [ vendor_id, ids ] if vendor_id.positive? && ids.any?
      end.group_by(&:first).transform_values { |pairs| pairs.flat_map(&:last).uniq }.first(MAX_VENDORS).to_h
    end

    def batches
      @batches ||= begin
        lines = @rfq.lines.listed.where(id: @picks.values.flatten).includes(:rfq).index_by(&:id)
        vendors = Vendor.where(id: @picks.keys).index_by(&:id)
        names = RfqCommodity.pluck(:letter, :name).to_h
        @picks.filter_map do |vendor_id, ids|
          vendor = vendors[vendor_id]
          next unless vendor

          parts = ids.filter_map { |id| lines[id] }.sort_by(&:quote_number).map do |line|
            { line: line, category: self.class.category(line, names), files: files_by_line[line.id] || [] }
          end
          { vendor: vendor, recipients: vendor.email_list, parts: parts } if parts.any?
        end
      end
    end

    def problems
      @problems ||= begin
        list = []
        list << "Choose at least one supplier for a part." if batches.empty?
        list << "Some suppliers or parts were not found: reload the page." if batches.size < @picks.size
        batches.each do |batch|
          list << "#{batch[:vendor].name} has no email: add one on the Vendors page or untick it." if batch[:recipients].empty?
        end
        parts = batches.flat_map { |b| b[:parts] }.uniq { |p| p[:line].id }
        parts.each do |part|
          line = part[:line]
          list << "Quote #{line.quote_number} (#{line.part_number}) is NQ: untick it." if line.decision == "nq"
          list << "Quote #{line.quote_number} (#{line.part_number}) has no sanitised drawing yet: sanitise it first." if part[:files].empty?
          list.concat(self.class.content_problems(line, [ line.sash_pn, part[:category], *part[:files].map(&:last) ]))
        end
        list.concat(pack.problems) if parts.any?
        list.uniq
      end
    end

    # Records the sends and queues one email per supplier (RfqSupplierMailer#request_quote, deliver_later).
    def call
      raise Blocked, problems if problems.any?

      now = Time.current
      records = []
      RfqSupplierSend.transaction do
        batches.each do |batch|
          key = SecureRandom.uuid
          sends = batch[:parts].map do |part|
            line = part[:line]
            RfqSupplierSend.create!(
              rfq_line: line, vendor: batch[:vendor], sent_by: @user, sent_at: now, batch: key, sash_pn: line.sash_pn,
              category: part[:category], eau: line.eau, unit: nil, recipients: batch[:recipients].join(", "),
              files: part[:files].map { |drawing, name| { "drawing_id" => drawing.id, "name" => name } }
            )
          end
          # The email's own checks, now, on what was just recorded: a send the email would refuse is not saved as sent.
          refused = RfqSupplierMailer.problems(sends)
          raise Blocked, refused if refused.any?

          records.concat(sends)
          batch[:batch] = key
        end
      end
      batches.each { |batch| RfqSupplierMailer.with(vendor: batch[:vendor], batch: batch[:batch]).request_quote.deliver_later }
      records
    end

    private

    def pack
      @pack ||= Rfqs::SupplierPack.new(@rfq, line_ids: batches.flat_map { |b| b[:parts].map { |p| p[:line].id } }.uniq)
    end

    # { line id => [[drawing, name in the email], …] }: the parts' sanitised drawings (Rfqs::SupplierPack#files).
    def files_by_line
      @files_by_line ||= Rfqs::SupplierPack.new(@rfq, line_ids: @picks.values.flatten.uniq).files
                                           .group_by { |line, _drawing, _name| line.id }
                                           .transform_values { |list| list.map { |_line, drawing, name| [ drawing, name ] } }
    end
  end
end
