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
  # "Review and send" (point 4, 24 Dec 2026): a pick may carry the user's changes to that supplier's email: `subject`,
  # `intro` / `closing` (the text above / below the parts table; the table is always built by RfqSupplierMailer), `cc`
  # (extra addresses), `to` (the supplier's addresses: the vendor's emails unless changed), `reply_to` (the sender's own
  # email unless changed) and `removed_drawing_ids` (drawings not attached). What the user typed is checked like the rest
  # (.text_problems: no Deere number, quote number, RFQ number or name; .cc_problems), and kept on the sends. A part
  # whose drawings were all removed may still go: the email then says "None attached" for it (the review window says so).
  #
  # Sender and contents (point 8, 25 Dec 2026): a pick may also carry `eau` ({ line id => the EAU to send }, a positive
  # number; blank or the part's own EAU: the part's EAU), kept on the send (RfqSupplierSend#eau) and shown in the email.
  # A supplier never sent to before (no RfqSupplierSend to one of its own addresses) gets the SASH company introduction in its email's default text
  # (`first_mail`, kept on the sends as `company_intro`); a known supplier gets the short text.
  #
  #   send = Rfqs::SupplierSend.new(rfq, [{ vendor_id: 3, line_ids: [11, 12], cc: ["a@b.com"] }], user: current_user)
  #   send.batches    # => [{ vendor:, recipients:, cc:, subject:, intro:, closing:, defaults:, first_mail:,
  #                   #       parts: [{ line:, category:, eau:, eau_edited:, eau_error:, files: [[drawing, name], …], removed: […], all_files: […] }] }]
  #   send.problems   # => [] or ["…"]
  #   send.previews   # => [{ batch:, message: }]: each email as it would go (rendered, never delivered)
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
    MAX_CC = 10
    MAX_SUBJECT = 200
    MAX_TEXT = 4000
    # The largest EAU a send can hold (rfq_supplier_sends.eau is numeric(15,3)).
    MAX_EAU = 10**12
    # Words an email to a supplier never holds.
    FORBIDDEN_WORDS = /DEERE|JOHN\s*DEERE|JDSN/i
    # In text a user typed: also "JD" on its own, and a number with Deere's JX prefix (e.g. JXRE545573).
    TYPED_FORBIDDEN = /\bJD\b|\bJX[\s-]*[A-Z]{0,4}[\s-]*\d{3,}/i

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

    # Why text the user typed into the email to a supplier (`texts`: { what => text }, e.g. subject:) cannot go: it names
    # Deere (Deere, John Deere, JD, JDSN), carries a Deere part number or a quote number of any part of this RFQ (with or
    # without spaces, dashes or JX), the Deere RFQ number, or a JX… number. Blank texts are skipped.
    def self.text_problems(rfq, label, texts)
      lines = rfq.lines.listed.to_a
      rfq_number = SashPartNumber.bare(rfq.rfq_number)
      texts.filter_map do |what, text|
        next if text.blank?

        bare = SashPartNumber.bare(text)
        deere = lines.find do |l|
          own = SashPartNumber.bare(l.part_number)
          core = own.delete_prefix("JX")
          own.present? && (bare.include?(own) || (core.length >= 4 && bare.include?(core)))
        end
        quote = lines.find { |l| (number = SashPartNumber.bare(l.quote_number)).length >= 4 && bare.include?(number) }
        if deere then "#{label}: the #{what} carries the Deere part number #{deere.part_number}: take it out."
        elsif text.match?(FORBIDDEN_WORDS) || text.match?(TYPED_FORBIDDEN) then "#{label}: the #{what} names Deere or a Deere number (Deere, JD, JDSN, JX…): take it out."
        elsif quote then "#{label}: the #{what} carries the Deere quote number #{quote.quote_number}: take it out."
        elsif rfq_number.length >= 4 && bare.include?(rfq_number) then "#{label}: the #{what} carries the Deere RFQ number: take it out."
        end
      end
    end

    # Why these CC addresses cannot be used: not an email address, too many.
    def self.cc_problems(label, cc)
      address_problems(label, "CC", cc)
    end

    # Why these addresses (`what`: "CC", "To") cannot be used: not an email address, too many.
    def self.address_problems(label, what, list)
      bad = list.reject { |address| address.match?(URI::MailTo::EMAIL_REGEXP) }.map { |address| "#{label}: #{what} \"#{address}\" is not an email address." }
      bad << "#{label}: at most #{MAX_CC} #{what} addresses." if list.size > MAX_CC
      bad
    end

    # Why the Reply-to cannot be used (blank: the sender's own email).
    def self.reply_to_problems(label, reply_to)
      return [] if reply_to.blank? || reply_to.match?(URI::MailTo::EMAIL_REGEXP)

      [ "#{label}: Reply-to \"#{reply_to}\" is not an email address." ]
    end

    # Why each part cannot go to a supplier yet, shown on its card in Send to suppliers before any supplier is ticked
    # (so the review does not open on a part that is refused): { line id => ["No SASH PN", …] }; [] when it can go.
    # The same checks as #problems: a usable SASH PN, a sanitised drawing, one not out of date.
    def self.blocked(rfq, lines)
      files = Rfqs::SupplierPack.new(rfq, line_ids: lines.map(&:id)).files.group_by { |line, _drawing, _name| line.id }
      lines.to_h do |line|
        list = []
        why = SashPartNumber.problem(line.sash_pn, line.part_number)
        list << why.upcase_first if why
        list << "No sanitised drawing yet" unless files[line.id]
        files.fetch(line.id, []).each do |l, drawing, _name|
          stale = Rfqs::SupplierPack.stale_reason(l, drawing)
          list << stale.to_s.delete_suffix(".") if stale
        end
        [ line.id, list.uniq ]
      end
    end

    # The part category shown to the supplier: the commodity name of the part's letter (e.g. Hardware), or the RFQ's
    # Part category.
    def self.category(line, names = RfqCommodity.pluck(:letter, :name).to_h)
      names[line.commodity_letter].presence || line.rfq.part_category.presence
    end

    def initialize(rfq, picks, user:)
      @rfq = rfq
      @user = user
      @changes = {}
      @picks = Array(picks).filter_map do |pick|
        vendor_id = pick[:vendor_id].to_i
        ids = Array(pick[:line_ids]).map(&:to_i).uniq
        next unless vendor_id.positive? && ids.any?

        @changes[vendor_id] ||= changes_of(pick)
        [ vendor_id, ids ]
      end.group_by(&:first).transform_values { |pairs| pairs.flat_map(&:last).uniq }.first(MAX_VENDORS).to_h
    end

    def batches
      @batches ||= begin
        lines = @rfq.lines.listed.where(id: @picks.values.flatten).includes(:rfq).index_by(&:id)
        vendors = Vendor.where(id: @picks.keys).index_by(&:id)
        names = RfqCommodity.pluck(:letter, :name).to_h
        company = RfqSupplierMailer.company_of(@rfq)
        # Suppliers sent an RFQ email before: theirs leaves out the company introduction. Only an email that went to one of
        # the supplier's own addresses counts: a test sent to a SASH address (24 Dec 2026: Apls Automotive's sends all went
        # to sajal.saini@…) never reached the supplier, so its first real email still introduces SASH.
        known = RfqSupplierSend.where(vendor_id: @picks.keys).distinct.pluck(:vendor_id, :recipients).filter_map do |id, to|
          own = vendors[id]&.email_list&.map(&:downcase).to_a
          id if to.to_s.split(/\s*,\s*/).any? { |address| own.include?(address.strip.downcase) }
        end.to_set
        @picks.filter_map do |vendor_id, ids|
          vendor = vendors[vendor_id]
          next unless vendor

          change = @changes[vendor_id] || {}
          parts = ids.filter_map { |id| lines[id] }.sort_by(&:quote_number).map do |line|
            all = files_by_line[line.id] || []
            removed, kept = all.partition { |drawing, _name| change[:removed]&.include?(drawing.id) }
            { line: line, category: self.class.category(line, names), files: kept, removed: removed, all_files: all,
              **eau_of(line, change.dig(:eau, line.id)) }
          end
          next if parts.empty?

          first_mail = !known.include?(vendor.id)
          defaults = { subject: RfqSupplierMailer.default_subject(company, parts.size, Date.current),
                       intro: RfqSupplierMailer.default_intro(vendor, company, first: first_mail),
                       closing: RfqSupplierMailer.default_closing(@user, company),
                       to: vendor.email_list, reply_to: @user&.email.to_s }
          # A text left as it was (or emptied) is not a change: the email's default is used.
          own = %i[subject intro closing].to_h { |key| [ key, (change[key] if change[key].present? && change[key] != defaults[key]) ] }
          # To and Reply-to as the user set them; the same as the default is no change.
          to = change[:to] if change[:to] && change[:to].map(&:downcase).sort != defaults[:to].map(&:downcase).sort
          reply_to = change[:reply_to] if change[:reply_to].present? && change[:reply_to].casecmp?(defaults[:reply_to]) == false
          { vendor: vendor, recipients: to || vendor.email_list, to_edited: !to.nil?, reply_to: reply_to, cc: change[:cc] || [], parts: parts,
            defaults: defaults, first_mail: first_mail, **own }
        end
      end
    end

    def problems
      @problems ||= begin
        list = []
        list << "Choose at least one supplier for a part." if batches.empty?
        list << "Some suppliers or parts were not found: reload the page." if batches.size < @picks.size
        others = other_suppliers_by_email
        batches.each do |batch|
          name = batch[:vendor].name
          label = "Email to #{name}"
          if batch[:recipients].empty?
            list << (batch[:to_edited] ? "#{label}: add at least one To address." : "#{name} has no email: add one on the Vendors page or untick it.")
          end
          list.concat(self.class.address_problems(label, "To", batch[:recipients])) if batch[:to_edited]
          list.concat(self.class.reply_to_problems(label, batch[:reply_to]))
          list << "#{label}: the subject is longer than #{MAX_SUBJECT} characters." if batch[:subject].to_s.length > MAX_SUBJECT
          %i[intro closing].each { |key| list << "#{label}: the text is longer than #{MAX_TEXT} characters." if batch[key].to_s.length > MAX_TEXT }
          list.concat(self.class.text_problems(@rfq, label, subject: batch[:subject], "text above the parts": batch[:intro], "text below the parts": batch[:closing]))
          list.concat(self.class.cc_problems(label, batch[:cc]))
          batch[:parts].each do |part|
            next unless part[:eau_error]

            list << "#{label}: the EAU of #{part[:line].sash_pn.presence || "quote #{part[:line].quote_number}"} " \
                    "(\"#{part[:eau_error]}\") must be a positive number below #{MAX_EAU.to_fs(:delimited)}."
          end
          # A copy to another supplier would show it this supplier's request (and prices asked): not in To or CC, nor as
          # the Reply-to (its replies would reach that supplier).
          { "CC" => batch[:cc], "To" => batch[:recipients], "Reply-to" => [ batch[:reply_to] ].compact }.each do |what, addresses|
            addresses.each do |address|
              other = others[address.downcase]
              list << "#{label}: #{what} #{address} is the email of the supplier #{other.name}: suppliers never see each other's requests." if other && other.id != batch[:vendor].id
            end
          end
        end
        parts = batches.flat_map { |b| b[:parts] }.uniq { |p| p[:line].id }
        parts.each do |part|
          line = part[:line]
          list << "Quote #{line.quote_number} (#{line.part_number}) is NQ: untick it." if line.decision == "nq"
          list << "Quote #{line.quote_number} (#{line.part_number}) has no sanitised drawing yet: sanitise it first." if part[:all_files].empty?
        end
        batches.flat_map { |b| b[:parts] }.each do |part|
          list.concat(self.class.content_problems(part[:line], [ part[:line].sash_pn, part[:category], *part[:files].map(&:last) ]))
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
          sends = sends_of(batch, now, key).each(&:save!)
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

    # Each supplier's email as it would go, from sends not saved: rendered by RfqSupplierMailer, never delivered (only
    # `.message` is read; no deliver call), nothing recorded.
    def previews
      now = Time.current
      batches.map do |batch|
        { batch: batch, message: RfqSupplierMailer.with(vendor: batch[:vendor], sends: sends_of(batch, now, nil)).request_quote.message }
      end
    end

    private

    # The RfqSupplierSend rows of one supplier's email (not saved).
    def sends_of(batch, now, key)
      batch[:parts].map do |part|
        line = part[:line]
        RfqSupplierSend.new(
          rfq_line: line, vendor: batch[:vendor], sent_by: @user, sent_at: now, batch: key, sash_pn: line.sash_pn,
          category: part[:category], eau: part[:eau], unit: nil, recipients: batch[:recipients].join(", "), company_intro: batch[:first_mail],
          files: part[:files].map { |drawing, name| { "drawing_id" => drawing.id, "name" => name } },
          removed_files: part[:removed].map { |drawing, name| { "drawing_id" => drawing.id, "name" => name } },
          subject: batch[:subject], intro: batch[:intro], closing: batch[:closing], cc: batch[:cc].join(", ").presence,
          reply_to: batch[:reply_to]
        )
      end
    end

    # The EAU sent for `line`: the one the user typed (`typed`: "1,200" or 1200; blank: none), else the part's own.
    # { eau:, eau_edited:, eau_error: the text typed when it is no positive number (the part's EAU is kept meanwhile) }.
    def eau_of(line, typed)
      text = typed.to_s.delete(", _")
      return { eau: line.eau, eau_edited: false, eau_error: nil } if text.empty?

      value = (text.to_d if text.match?(/\A\d+(\.\d+)?\z/))
      return { eau: line.eau, eau_edited: false, eau_error: typed.to_s.strip } unless value&.positive? && value < MAX_EAU

      value = value.round(3)
      edited = line.eau.nil? || value != line.eau.to_d
      { eau: edited ? value : line.eau, eau_edited: edited, eau_error: nil }
    end

    # The user's changes in one pick: texts trimmed (Windows line ends made plain), CC and To addresses split and
    # deduplicated (To: nil when not sent, so the vendor's emails stay), the Reply-to trimmed, the EAUs typed
    # ({ line id => text }).
    def changes_of(pick)
      text = ->(value) { value.to_s.gsub(/\r\n?/, "\n").strip }
      addresses = ->(value) { Array(value).flat_map { |v| v.to_s.split(/[\s,;]+/) }.map(&:strip).reject(&:empty?).uniq(&:downcase) }
      { subject: text.call(pick[:subject]).squish.presence, intro: text.call(pick[:intro]).presence, closing: text.call(pick[:closing]).presence,
        cc: addresses.call(pick[:cc]), to: (addresses.call(pick[:to]) if pick.key?(:to)), reply_to: pick[:reply_to].to_s.strip.presence,
        removed: Array(pick[:removed_drawing_ids]).map(&:to_i).to_set,
        eau: (pick[:eau].is_a?(Hash) ? pick[:eau] : {}).to_h { |id, value| [ id.to_s.to_i, value.to_s ] } }
    end

    # { email (lower case) => vendor } of every vendor.
    def other_suppliers_by_email
      Vendor.where.not(email: [ nil, "" ]).each_with_object({}) do |vendor, map|
        vendor.email_list.each { |address| map[address.downcase] ||= vendor }
      end
    end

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
