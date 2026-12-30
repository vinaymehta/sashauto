module Api
  # RFQs page (SOP "JDSN RFQ Download, RFQ Preparation and Drawing Sanitisation"): the open John Deere RFQs of SASH
  # India and SASH Inc from the JDSN RFQ dumps, with the tracker columns (Entity, RFQ No., Part Category, Due Date,
  # Quote Submitted), new RFQs and changed due dates of the latest dump highlighted. Upload a dump by hand, or run the
  # RFQ sync (RfqSyncJob) and enter the SMS OTP it waits for. Each RFQ's parts (quote lines) and Deere drawings come from
  # the RFQ in JDSN (SOP Part B, Get details from JDSN); a part without drawing gets the SOP's "no drawing" comment in
  # JDSN only after an RFQ user confirms it here (#request_drawing), the one thing ever written to JDSN.
  #
  # Only users with RFQ access (users.rfq_access) reach any of it, admins included: Deere RFQ data, drawings and
  # standards must not be visible to anyone else (SOP section 0, Access). The others get 404, as if it did not exist.
  class RfqsController < ApplicationController
    before_action :require_rfq_access

    SORTS = {
      "due_date" => "rfqs.due_date", "rfq_number" => "rfqs.rfq_number", "entity" => "rfqs.entity",
      "part_category" => "rfqs.part_category", "updated_at" => "rfqs.updated_at"
    }.freeze
    DUE_SOON_DAYS = 7
    # Quote submitted: the person who changed it may undo it for this long (client feedback 22 Dec 2026, point 7).
    UNDO_MINUTES = 30

    def index
      scope = Rfq.all
      entity = Rfq::ENTITY_KEYS.include?(params[:entity]) ? params[:entity] : nil
      scope = scope.where(entity: entity) if entity
      scope = case params[:status]
      when "closed" then scope.where(open: false)
      when "all" then scope
      else scope.open
      end
      # A search looks in every tab (client feedback 23 Dec 2026, point 5): the page sends view "all" while searching
      # (or the tab picked to narrow the matches), each row says its tab (rfq_json `tab`), and the tabs count the matches.
      q = params[:q].to_s.strip.first(100)
      scope = search(scope, q) if q.present?
      # The tabs and cards count what the list shows: this entity, Status and search (#counts).
      by_status = scope
      # Client feedback 22 Dec 2026, point 5: the list's tabs. Open = due today or later (or no due date yet), the default;
      # Past due = due date passed, not archived yet; Archived (Rfq scopes, Rfqs::Decisions).
      scope = in_view(scope, params[:view])
      latest = RfqDump.latest_by_entity
      latest_ids = latest.values.map(&:id)
      scope = case params[:flag]
      when "new" then scope.where(new_in_dump_id: latest_ids)
      when "due_changed" then scope.where(due_changed_in_dump_id: latest_ids)
      when "due_soon" then scope.where(quote_submitted: false, due_date: request_today..(request_today + DUE_SOON_DAYS))
      when "not_submitted" then scope.where(quote_submitted: false)
      when "no_drawing" then scope.where(id: RfqLine.without_drawing.select(:rfq_id))
      when "no_details" then scope.where(details_synced_at: nil)
      else scope
      end
      scope, sort, direction = apply_sort(scope.includes(:quote_submitted_by, :quote_submitted_changed_by), SORTS, default: "due_date")
      rfqs, meta = paginate(scope)
      @line_counts = line_counts(rfqs.map(&:id))
      render json: { data: rfqs.map { |r| rfq_json(r, latest_ids) }, meta: meta.merge(sort: sort, direction: direction, counts: counts(by_status, entity, latest_ids)),
                     dumps: Rfq::ENTITY_KEYS.to_h { |e| [ e, latest[e] && dump_json(latest[e]) ] } }
    end

    # GET /api/rfqs/:id: the RFQ with its quote lines (parts) and their drawings.
    def show
      rfq = Rfq.find(params[:id])
      render json: { data: detail_json(rfq) }
    end

    # POST /api/rfqs/:id/details: reads this RFQ from JDSN now (quote lines, drawings; RfqSyncJob with `only`).
    def details
      rfq = Rfq.find(params[:id])
      return render_error("A Deere sync is already running. Wait for it to finish.", :conflict) if PortalSync.running?

      RfqSync.write(state: "queued", trigger: "manual", by: current_user.name, requested_at: Time.current, scope: "details")
      RfqSyncJob.perform_later("manual", current_user.id, [ rfq.id ])
      audit("rfq.details_requested", subject: rfq, rfq_number: rfq.rfq_number)
      render json: { data: sync_json }, status: :accepted
    end

    # POST /api/rfqs/:id/request_drawing { line_ids }: an RFQ user confirms the SOP's "no drawing" comment on these parts
    # (each without drawing). They are queued and the RFQ sync posts them in JDSN, now when no sync is running, else on
    # the next run.
    def request_drawing
      rfq = Rfq.find(params[:id])
      ids = Array(params[:line_ids]).map(&:to_i).uniq.first(500)
      lines = rfq.lines.without_drawing.where(id: ids).where(comment_status: [ nil, "failed" ])
      return render_error("None of these parts can get the comment: each must be without drawing and not requested yet.", :unprocessable_content) if lines.none?

      chosen = lines.order(:quote_number).pluck(:id, :quote_number, :part_number)
      count = RfqLine.where(id: chosen.map(&:first)).update_all(comment_status: "queued", comment_requested_by_id: current_user.id,
                                                                comment_requested_at: Time.current, comment_error: nil, updated_at: Time.current)
      audit("rfq.drawing_comment_confirmed", subject: rfq, rfq_number: rfq.rfq_number, quote_numbers: chosen.map(&:second),
                                             part_numbers: chosen.map(&:third), comment: JdsnRfqPortal::NO_DRAWING_COMMENT)
      # Posted now, or, while another Deere run holds the sign-in (the keep-alive, the standards download, a price
      # lookup, another sync), as soon as it ends: the job waits for the lock (RfqSyncJob::LOCK_WAIT) instead of failing.
      # A run already queued for comments and not at them yet posts these too: no second run (RfqSync.claim_comment_run).
      started = !PortalSync.running?
      if RfqSync.claim_comment_run
        RfqSync.write(state: "queued", trigger: "manual", by: current_user.name, requested_at: Time.current, scope: "details") if started
        RfqSyncJob.perform_later("manual", current_user.id, [ rfq.id ])
      end
      render json: { data: detail_json(rfq.reload), queued: count, started: started }
    end

    # POST /api/rfqs/:id/cancel_request { line_id }: takes back a confirmed comment not posted yet.
    def cancel_request
      rfq = Rfq.find(params[:id])
      line = rfq.lines.find_by!(id: params[:line_id], comment_status: "queued")
      line.update!(comment_status: nil, comment_requested_by: nil, comment_requested_at: nil)
      audit("rfq.drawing_comment_cancelled", subject: rfq, rfq_number: rfq.rfq_number, quote_number: line.quote_number, part_number: line.part_number)
      render json: { data: detail_json(rfq.reload) }
    end

    # GET /api/rfqs/:id/line_items: the Quote Line Items file downloaded from JDSN.
    def line_items
      rfq = Rfq.find(params[:id])
      return render_error("No Quote Line Items file yet: get the details from JDSN.", :not_found) unless rfq.line_items_file.attached?

      audit("rfq.line_items_downloaded", subject: rfq, rfq_number: rfq.rfq_number)
      send_data rfq.line_items_file.download, filename: rfq.line_items_file.filename.to_s, type: rfq.line_items_file.content_type, disposition: "attachment"
    end

    # GET /api/rfqs/:id/drawings/:drawing_id: a Deere drawing as downloaded from JDSN (internal only).
    def drawing
      rfq = Rfq.find(params[:id])
      drawing = RfqDrawing.joins(:rfq_line).where(rfq_lines: { rfq_id: rfq.id }).find(params[:drawing_id])
      return render_error("The file is missing.", :not_found) unless drawing.file.attached?

      audit("rfq.drawing_downloaded", subject: rfq, rfq_number: rfq.rfq_number, filename: drawing.filename)
      send_data drawing.file.download, filename: drawing.filename, type: drawing.file.content_type,
                                       disposition: params[:inline] == "1" && drawing.file.content_type == "application/pdf" ? "inline" : "attachment"
    end

    # POST /api/rfqs/:id/drawings/:drawing_id/sanitise: cleans the drawing (SOP Part F, Rfqs::DrawingSanitiser) and keeps
    # the result (ready for the pack). The part needs its SASH PN first (Part E).
    def sanitise_drawing
      rfq = Rfq.find(params[:id])
      drawing = drawing_of(rfq)
      Rfqs::SanitiseDrawing.call(drawing, by: current_user)
      audit("rfq.drawing_sanitised", subject: rfq, rfq_number: rfq.rfq_number, quote_number: drawing.rfq_line.quote_number,
                                     part_number: drawing.rfq_line.part_number, drawing: drawing.filename, warnings: drawing.sanitise_warnings.size)
      render json: { data: detail_json(rfq) }
    rescue Rfqs::SanitiseDrawing::Error => e
      render_error e.message, :unprocessable_content
    end

    # GET /api/rfqs/:id/drawings/:drawing_id/sanitised: the cleaned PDF (internal; only a supplier ever gets it, by hand).
    def sanitised_drawing
      drawing = drawing_of(Rfq.find(params[:id]))
      return render_error("Not sanitised yet.", :not_found) unless drawing.sanitised_file.attached?

      send_data drawing.sanitised_file.download, filename: drawing.sanitised_filename.presence || "sanitised.pdf",
                type: "application/pdf", disposition: params[:inline] == "1" ? "inline" : "attachment"
    end

    # GET /api/rfqs/:id/standards/:standard_id: serve the referenced Deere standard PDF for an RFQ drawing's reference
    # (the "View standard" link). standard_id is the RfqDrawingStandard id. RFQ users only; stays inside the app.
    def standard
      ds = drawing_standard_of(Rfq.find(params[:id]))
      standard = ds.rfq_standard
      return render_error("Standard not downloaded yet.", :not_found) unless standard&.file&.attached?

      send_data standard.file.download, filename: standard.file.filename.to_s,
                type: standard.file.content_type || "application/pdf",
                disposition: params[:inline] == "1" ? "inline" : "attachment"
    end

    # PATCH /api/rfqs/:id/standards/:standard_id { requirement }: the requirement note for one Deere standard reference on a
    # drawing (SOP Part F step 8: a person copies the requirement the supplier needs). Filled automatically from the
    # downloaded standard first; this corrects it. No Deere name or standard number may be in it.
    def update_requirement
      rfq = Rfq.find(params[:id])
      ds = drawing_standard_of(rfq)
      text = params[:requirement].to_s.strip.first(2000)
      if text.upcase.match?(/DEERE|JOHN|\bJ[DX]/)
        return render_error("The note may not name Deere or a Deere standard/part number: write the requirement only.", :unprocessable_content)
      end

      # The person's note (or a deliberate blank: no note needed) is kept from now on: the standards download never
      # writes over it (Rfqs::StandardRequirement.apply!).
      ds.update!(requirement: text.presence, requirement_manual: true)
      # The drawing needs sanitising again to carry the new note.
      drawing = ds.rfq_drawing
      drawing.update!(sanitise_status: "none") if drawing.sanitise_status.in?(%w[ready approved])
      audit("rfq.requirement_edited", subject: rfq, rfq_number: rfq.rfq_number, reference: ds.reference, drawing: drawing.filename,
                                      quote_number: drawing.rfq_line.quote_number, part_number: drawing.rfq_line.part_number)
      render json: { data: detail_json(rfq) }
    end

    # GET /api/rfqs/:id/sheet: the working sheet (SOP Part D): the RFQ and its parts with SASH PN (worked out again first,
    # so a part added to Products since takes its SASH PN there), Deere shop columns, online price and SASH's columns.
    def sheet
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      render json: { data: detail_json(rfq), commodities: RfqCommodity.order(:letter).map { |c| { letter: c.letter, name: c.name } } }
    end

    # PATCH /api/rfqs/:id/lines/:line_id: a part's working sheet columns. `commodity_letter` (blank: chosen from the
    # description again), `sash_pn` (typed by hand; blank: worked out again), the online price (`online_price`,
    # `price_currency`, `price_source`, `price_note`), SASH's `sash_moq`, `sash_price`, `sash_tooling_cost`, the
    # `quoted_vendor_id` (point 12) and, from the 25 Dec feedback, the typed weight (`weight`, `weight_unit`,
    # `weight_source`, `weight_url`; blank weight: taken off), the supplier's price (`supplier_price`,
    # `supplier_price_currency`) and the internal comment (`internal_comment`). Who and when are kept with each.
    def update_line
      rfq = Rfq.find(params[:id])
      line = rfq.lines.find(params[:line_id])
      number_was = line.sash_pn
      if params.key?(:commodity_letter)
        letter = params[:commodity_letter].to_s.strip.upcase
        return render_error("No commodity letter #{letter}: add it under Commodity letters first.", :unprocessable_content) if letter.present? && !RfqCommodity.exists?(letter: letter)

        line.assign_attributes(commodity_letter: letter.presence, commodity_manual: letter.present?)
        # The number is made again with the letter: chosen, or cleared (picked from the description again)
        # (Rfqs::SashNumbers), in place of one made by the rule or typed by hand, so it never keeps a letter the part no
        # longer records.
        line.assign_attributes(sash_pn: nil, sash_pn_source: nil, sash_pn_copied: false) if line.sash_pn_source.in?(%w[rule manual])
      end
      if params.key?(:sash_pn)
        number = params[:sash_pn].to_s.upcase.gsub(/\s+/, "")
        if number.empty?
          line.assign_attributes(sash_pn: nil, sash_pn_source: nil, sash_pn_copied: false)
        else
          problem = manual_number_problem(line, number)
          return render_error(problem, :unprocessable_content) if problem

          line.assign_attributes(sash_pn: number, sash_pn_source: "manual", sash_pn_copied: false)
        end
      end
      if params.key?(:online_price)
        price = decimal_param(:online_price)
        return render_error("The online price must be a number of 0 or more.", :unprocessable_content) if price == :invalid

        source = params[:price_source].presence
        return render_error("Say where the price came from.", :unprocessable_content) if price && !RfqLine::PRICE_SOURCES.key?(source)

        line.assign_attributes(online_price: price, price_currency: price ? (params[:price_currency].presence || "USD").to_s.upcase.first(3) : nil,
                               price_source: price ? source : nil, price_note: price ? params[:price_note].to_s.squish.first(500).presence : nil,
                               price_entered_by: price ? current_user : nil, price_entered_at: price ? Time.current : nil)
      end
      if params.key?(:quoted_vendor_id) # point 12: the supplier the Price is based on (blank: not known)
        vendor_id = params[:quoted_vendor_id].presence&.to_i
        return render_error("No such vendor.", :unprocessable_content) if vendor_id && !Vendor.exists?(vendor_id)

        line.quoted_vendor_id = vendor_id
      end
      if params.key?(:weight) # point 1 (25 Dec): a weight typed by a person, with its website and link
        problem = assign_typed_weight(line)
        return render_error(problem, :unprocessable_content) if problem
      end
      if params.key?(:supplier_price) # point 2a: the price the supplier quoted (beside SASH's own Price)
        value = decimal_param(:supplier_price)
        return render_error("The supplier price must be a number of 0 or more.", :unprocessable_content) if value == :invalid

        currency = value ? (params[:supplier_price_currency].presence || line.supplier_price_currency || "USD").to_s.upcase.first(3) : nil
        line.assign_attributes(supplier_price: value, supplier_price_currency: currency)
        line.assign_attributes(supplier_price_by: current_user, supplier_price_at: Time.current) if line.changed.intersect?(%w[supplier_price supplier_price_currency])
      end
      if params.key?(:internal_comment) # point 2e: free text, internal only
        line.internal_comment = params[:internal_comment].to_s.strip.first(2000).presence
        line.assign_attributes(internal_comment_by: current_user, internal_comment_at: Time.current) if line.internal_comment_changed?
      end
      { sash_moq: "MOQ", sash_price: "Price", sash_tooling_cost: "Tooling cost" }.each do |field, name|
        next unless params.key?(field)

        value = decimal_param(field)
        return render_error("#{name} must be a number of 0 or more.", :unprocessable_content) if value == :invalid

        line[field] = value
      end
      # SASH's own columns: who typed them last and when.
      line.assign_attributes(sash_entered_by: current_user, sash_entered_at: Time.current) if line.changed.intersect?(%w[sash_moq sash_price sash_tooling_cost])
      return render_error(line.errors.full_messages.to_sentence, :unprocessable_content) unless line.save

      changes = line.previous_changes.except("updated_at").keys
      sash_values = line.previous_changes.slice("sash_moq", "sash_price", "sash_tooling_cost").transform_values { |pair| pair.map { |v| v&.to_s("F") } }
      logged = log_values(line) # before Rfqs::SashNumbers, which may save the line again
      # A drawing already sanitised keeps its copy under the old SASH PN: the working sheet and the RFQ show a warning on
      # it until someone presses Sanitise again (the Supplier pack and Send to suppliers refuse it meanwhile).
      Rfqs::SashNumbers.call([ line ])
      audit("rfq.line_updated", subject: rfq, rfq_number: rfq.rfq_number, quote_number: line.quote_number, part_number: line.part_number,
                                changes: changes, sash_pn: [ number_was, line.sash_pn ], **sash_values.symbolize_keys, **logged)
      render json: { data: line_json(line.reload) }
    end

    # GET /api/rfqs/:id/log { part, who, type, from, to, order, page, per_page }: the working sheet's Log (client feedback
    # 24 Dec 2026, point 1): what changed on the RFQ, when and by whom, people and JDSN sync (Rfqs::ChangeLog), filtered
    # and paged here, with what each filter offers. Part by part (each part's changes together, latest first) unless
    # `order` is "time" (all changes latest first); group_counts: each part's changes, for its heading.
    def change_log
      rfq = Rfq.find(params[:id])
      history = Rfqs::ChangeLog.new(rfq)
      entries = history.entries
      found = history.filter(entries, part: params[:part].to_s.first(50), who: params[:who].presence, type: params[:type].presence,
                                      from: day_param(:from), to: day_param(:to))
      found = history.part_wise(found) unless params[:order] == "time"
      rows, meta = paginate_array(found)
      render json: { data: rows, meta: meta, options: history.options(entries), group_counts: history.group_counts(found) }
    end

    # GET /api/rfqs/:id/lines/:line_id/image: the part's Deere shop photo.
    def line_image
      line = Rfq.find(params[:id]).lines.find(params[:line_id])
      return head(:not_found) unless line.shop_image.attached?

      expires_in 1.hour, public: false
      send_data line.shop_image.download, filename: line.shop_image.filename.to_s, type: line.shop_image.content_type, disposition: "inline"
    end

    # POST /api/rfqs/:id/shop_lookup { all }: looks the parts up on the Deere shop again (link, description, photo).
    def shop_lookup
      rfq = Rfq.find(params[:id])
      RfqShopLookupJob.perform_later(rfq.id, ActiveModel::Type::Boolean.new.cast(params[:all]) == true)
      audit("rfq.shop_lookup_requested", subject: rfq, rfq_number: rfq.rfq_number)
      render json: { data: { queued: true } }, status: :accepted
    end

    # POST /api/rfqs/:id/shop_price { all }: fills the online price from the Deere shop (SOP Part D: zip 60191, first
    # dealer). A headless browser, so slower; `all` re-prices every part, else only parts without a price yet.
    def shop_price
      rfq = Rfq.find(params[:id])
      RfqShopPriceJob.perform_later(rfq.id, ActiveModel::Type::Boolean.new.cast(params[:all]) == true)
      audit("rfq.shop_price_requested", subject: rfq, rfq_number: rfq.rfq_number)
      render json: { data: { queued: true } }, status: :accepted
    end

    # GET /api/rfqs/:id/working_sheet: "RFQ <number> Working Sheet.xlsx" (internal: Deere PN and SASH PN side by side).
    def working_sheet
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      audit("rfq.working_sheet_downloaded", subject: rfq, rfq_number: rfq.rfq_number)
      send_data Rfqs::WorkingSheetExport.call(rfq), filename: "RFQ #{rfq.rfq_number} Working Sheet.xlsx",
                                                     type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", disposition: "attachment"
    end

    # GET /api/rfqs/:id/pack: "RFQ <n>.zip", the SOP's whole folder tree (Part C; Rfqs::FolderExport) with only this RFQ
    # under "John Deere (JDSN)": the Master Working (every open RFQ) and both entities' latest dumps under INTERNAL, and the
    # RFQ's folder (INTERNAL with Quote Line Items, Working Sheet, 01 Deere Original, 02 JD Standards; 03 Sanitised as
    # <SASH PN>_<rev>.pdf), with a README.txt naming what was left out. Internal only: what goes to a supplier is the
    # Supplier pack (#supplier_pack).
    def pack
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      file = Rfqs::FolderExport.tempfile([ rfq ])
      audit("rfq.pack_downloaded", subject: rfq, rfq_number: rfq.rfq_number)
      send_zip(file, "#{Rfqs::Pack.root_name(rfq)}.zip")
    end

    # GET /api/rfqs/:id/supplier_pack/check: whether the Supplier pack can be made (Rfqs::SupplierPack#problems), how
    # many drawings it holds and how many are left out (not sanitised).
    def supplier_pack_check
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      pack = Rfqs::SupplierPack.new(rfq)
      render json: { data: { problems: pack.problems, files: pack.files.size, left_out: pack.left_out } }
    end

    # GET /api/rfqs/:id/supplier_pack: "Supplier pack <date>.zip", only the sanitised drawings named <SASH PN>_<rev>.pdf
    # (Rfqs::SupplierPack): what may go to a supplier. Refused while a part's SASH PN is missing or a Deere number.
    def supplier_pack
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      pack = Rfqs::SupplierPack.new(rfq)
      file = pack.tempfile
      audit("rfq.supplier_pack_downloaded", subject: rfq, rfq_number: rfq.rfq_number, files: pack.files.map(&:last))
      send_zip(file, pack.filename)
    rescue Rfqs::SupplierPack::Blocked => e
      render_error e.message, :unprocessable_content, details: { problems: e.problems }
    end

    # GET /api/rfqs/folder { entity }: "RFQs <date>.zip", the same tree with a folder for every open RFQ (of the entity
    # given, india or inc; the Master Working still lists every open RFQ).
    def folder
      entity = Rfq::ENTITY_KEYS.include?(params[:entity]) ? params[:entity] : nil
      rfqs = (entity ? Rfq.open.where(entity: entity) : Rfq.open).to_a
      refresh_sash_numbers(rfqs)
      file = Rfqs::FolderExport.tempfile(rfqs)
      audit("rfq.folder_downloaded", entity: entity, rfqs: rfqs.size)
      send_zip(file, "RFQs #{request_today.iso8601}.zip")
    end

    # PATCH /api/rfqs/:id { part_category, quote_submitted }: SASH's own tracker columns.
    def update
      rfq = Rfq.find(params[:id])
      rfq.part_category = params[:part_category].to_s.squish.presence if params.key?(:part_category)
      change_quote_submitted(rfq, ActiveModel::Type::Boolean.new.cast(params[:quote_submitted]) == true) if params.key?(:quote_submitted)
      return render_error(rfq.errors.full_messages.to_sentence, :unprocessable_content) unless rfq.save

      audit("rfq.updated", subject: rfq, rfq_number: rfq.rfq_number, changes: rfq.previous_changes.slice("part_category", "quote_submitted"))
      render json: { data: rfq_json(rfq, RfqDump.latest_by_entity.values.map(&:id)) }
    end

    # POST /api/rfqs/:id/undo_quote_submitted: takes back the last Quote submitted change (client feedback 22 Dec 2026,
    # point 7), for the person who made it within UNDO_MINUTES: the value comes back with its submitted by / at and changed
    # by / at as they were. Audited like the change.
    def undo_quote_submitted
      rfq = Rfq.find(params[:id])
      return render_error("Nothing to undo: only your own change of the last #{UNDO_MINUTES} minutes can be undone.", :unprocessable_content) unless quote_undo?(rfq)

      was = rfq.quote_submitted
      before = rfq.quote_submitted_undo
      rfq.update!(quote_submitted: before["quote_submitted"] == true, quote_submitted_at: before["quote_submitted_at"],
                  quote_submitted_by_id: before["quote_submitted_by_id"], quote_submitted_changed_at: before["quote_submitted_changed_at"],
                  quote_submitted_changed_by_id: before["quote_submitted_changed_by_id"], quote_submitted_undo: nil)
      audit("rfq.quote_submitted_undone", subject: rfq, rfq_number: rfq.rfq_number, quote_submitted: [ was, rfq.quote_submitted ])
      render json: { data: rfq_json(rfq, RfqDump.latest_by_entity.values.map(&:id)) }
    end

    # POST /api/rfqs/:id/decisions { line_ids, decision }: Quote or NQ for these parts (client feedback 22 Dec 2026, point
    # 6): "quote", "nq", or blank to clear. Who and when are kept on each part and the change is audited. An RFQ past its
    # due date with every part decided goes to the archive (Rfqs::Decisions).
    def decisions
      rfq = Rfq.find(params[:id])
      decision = params[:decision].presence
      return render_error("Choose Quote or NQ.", :unprocessable_content) if decision && !RfqLine::DECISIONS.include?(decision)

      lines = rfq.lines.listed.where(id: Array(params[:line_ids]).map(&:to_i).uniq.first(500)).order(:quote_number).to_a
      return render_error("None of these parts is on this RFQ.", :unprocessable_content) if lines.empty?
      # An archived RFQ has every part decided (Rfqs::Decisions.close_out): a decision there can change, not be cleared.
      if decision.nil? && rfq.archived_at
        return render_error("RFQ #{rfq.rfq_number} is archived: choose Quote or NQ for the part instead of clearing it.", :unprocessable_content)
      end

      changed = Rfqs::Decisions.set(lines, decision, user: current_user)
      if changed.any?
        audit("rfq.part_decision", subject: rfq, rfq_number: rfq.rfq_number, decision: decision,
                                   parts: changed.map { |line, was| { quote_number: line.quote_number, part_number: line.part_number, was: was } })
      end
      audit("rfq.archived", subject: rfq, rfq_number: rfq.rfq_number, due_date: rfq.due_date) if Rfqs::Decisions.archive_if_done(rfq, today: request_today)
      render json: { data: detail_json(rfq.reload) }
    end

    # POST /api/rfqs/import { file, entity }: an RFQ dump downloaded from JDSN by hand.
    def import
      entity = params[:entity].to_s
      return render_error("Choose SASH India or SASH Inc: an RFQ list is for one entity.", :unprocessable_content, code: "entity_required") unless Rfq::ENTITY_KEYS.include?(entity)

      file = params.require(:file)
      unless file.respond_to?(:path) && File.extname(file.original_filename.to_s).casecmp?(".xlsx")
        return render_error("Choose the .xlsx file downloaded from JDSN.", :unprocessable_content, code: "invalid_file")
      end
      return render_error("The file is larger than #{AppConfig.max_upload_bytes / 1.megabyte} MB.", :unprocessable_content, code: "invalid_file") if file.size > AppConfig.max_upload_bytes

      dump = Rfqs::DumpImport.call(path: file.path, filename: file.original_filename, entity: entity, source: "upload", user: current_user)
      render json: { data: dump_json(dump) }, status: :created
    rescue Rfqs::DumpImport::InvalidFile => e
      render_error e.message, :unprocessable_content, code: "invalid_file"
    end

    # GET /api/rfqs/sync: the RFQ sync's current or last run, and the SMS OTP it waits for.
    def sync_status
      render json: { data: sync_json }
    end

    # POST /api/rfqs/sync: runs the RFQ sync now.
    def sync
      return render_error("A Deere sync is already running. Wait for it to finish.", :conflict) if PortalSync.running?

      RfqSync.write(state: "queued", trigger: "manual", by: current_user.name, requested_at: Time.current)
      RfqSyncJob.perform_later("manual", current_user.id)
      audit("rfq.sync_requested")
      render json: { data: sync_json }, status: :accepted
    end

    # POST /api/rfqs/shop_prices: the online price of every part without one on the open RFQs (RfqShopPriceJob with no
    # RFQ), soonest due first, from Deere's public shop: no JDSN sign-in, no SMS. Started by a person (RFQs page,
    # Actions); nothing is queued when every part has a price. { parts: how many will be looked up }.
    def shop_prices
      parts = RfqShopPriceJob.unpriced_lines.count
      if parts.positive?
        RfqShopPriceJob.perform_later(nil)
        audit("rfq.shop_prices_requested", parts: parts)
      end
      render json: { data: { parts: parts } }, status: parts.positive? ? :accepted : :ok
    end

    # POST /api/rfqs/sync/otp { code }: the SMS code the RFQ sync waits for at Deere's OTP screen (its own request,
    # JdsnRfqPortal::OTP_KEY, never the John Deere order sync's).
    def otp
      code = params[:code].to_s.gsub(/\s+/, "")
      return render_error("Enter the code from the SMS.", :unprocessable_content) if code.empty?
      return render_error("The code is too long.", :unprocessable_content) if code.length > 20
      unless OtpHandoff.request(JdsnRfqPortal::OTP_KEY)&.dig("status") == "waiting" && OtpHandoff.submit(JdsnRfqPortal::OTP_KEY, code)
        return render_error("The sync is not waiting for a code any more.", :unprocessable_content)
      end

      audit("rfq.sync_otp_entered")
      render json: { data: sync_json }
    end

    private

    def require_rfq_access
      render_error("Not found.", :not_found) unless current_user&.rfq_access?
    end

    # A standard reference (RfqDrawingStandard) on one of this RFQ's drawings.
    def drawing_standard_of(rfq)
      RfqDrawingStandard.joins(rfq_drawing: :rfq_line).where(rfq_lines: { rfq_id: rfq.id }).find(params[:standard_id])
    end

    # The SASH PNs worked out again (a part added to Products since takes its SASH PN there) before a sheet or pack: of
    # one RFQ or several.
    def refresh_sash_numbers(rfqs)
      Rfqs::SashNumbers.call(RfqLine.listed.where(rfq_id: Array(rfqs).map(&:id)).to_a)
    end

    # Sends a ZIP built in a Tempfile in chunks, then deletes the file (TempfileBody), so a large one is never held in
    # memory whole.
    def send_zip(file, filename)
      send_file_headers!(type: "application/zip", disposition: "attachment", filename: filename)
      response.headers["Content-Length"] = file.size.to_s
      self.response_body = TempfileBody.new(file)
    rescue StandardError
      file.close!
      raise
    end

    # A Rack body streaming a Tempfile in 64 KB chunks and deleting it once the response is done (Rack calls close). No
    # to_path on purpose: Rack::Sendfile would hand the path to the web server after the file is gone.
    class TempfileBody
      def initialize(file)
        @file = file
      end

      def each
        @file.rewind
        while (chunk = @file.read(64.kilobytes))
          yield chunk
        end
      end

      def close
        @file.close!
      end
    end

    def drawing_of(rfq)
      RfqDrawing.joins(:rfq_line).where(rfq_lines: { rfq_id: rfq.id }).find(params[:drawing_id])
    end

    # The list's tab (point 5): Open (due today or later, or no due date yet), Past due (not archived yet), Archived.
    def in_view(scope, view)
      case view
      when "past_due" then scope.past_due(request_today)
      when "archived" then scope.archived
      when "all" then scope
      else scope.current(request_today)
      end
    end

    # The RFQs whose number, description, program, category or one of its parts matches `q`: the dump's part numbers and
    # each listed part's Deere part number, SASH PN and quote number. A part number is also found without Deere's JX and
    # whatever spaces, dashes or dots (point 7, PartNumberSearch).
    def search(scope, q)
      lines = PartNumberSearch.widen("l.part_number ILIKE :t OR l.sash_pn ILIKE :t OR l.quote_number ILIKE :t", %w[l.part_number l.sash_pn], q)
      dump_parts = PartNumberSearch.sql("pn.v", q)
      scope.where("rfqs.rfq_number ILIKE :t OR rfqs.description ILIKE :t OR rfqs.program ILIKE :t OR rfqs.part_category ILIKE :t " \
                  "OR array_to_string(rfqs.part_numbers, ' ') ILIKE :t " \
                  "#{"OR EXISTS (SELECT 1 FROM unnest(rfqs.part_numbers) AS pn(v) WHERE #{dump_parts}) " if dump_parts}" \
                  "OR EXISTS (SELECT 1 FROM rfq_lines l WHERE l.rfq_id = rfqs.id AND l.listed AND (#{lines}))",
                  t: "%#{Rfq.sanitize_sql_like(q)}%", **PartNumberSearch.binds(q))
    end

    # The list tab an RFQ is in (#in_view): archived, past_due or current (Open).
    def tab_of(rfq)
      return "archived" if rfq.archived_at

      rfq.due_date && rfq.due_date < request_today ? "past_due" : "current"
    end

    # The cards count the RFQs of the tab shown (`by_status`: the entity and Status chosen, in that tab), so a card's
    # number is what clicking it lists; the tabs count each tab of the same RFQs. While searching, `by_status` holds the
    # matches only, so the tabs say how many matches each tab has (and with view "all" the cards count every match).
    def counts(by_status, entity, latest_ids)
      base = in_view(by_status, params[:view])
      { open: base.count, new: base.where(new_in_dump_id: latest_ids).count, due_changed: base.where(due_changed_in_dump_id: latest_ids).count,
        due_soon: base.where(quote_submitted: false, due_date: request_today..(request_today + DUE_SOON_DAYS)).count,
        not_submitted: base.where(quote_submitted: false).count, closed: (entity ? Rfq.where(entity: entity) : Rfq).where(open: false).count,
        no_drawing: base.where(id: RfqLine.without_drawing.select(:rfq_id)).count, no_details: base.where(details_synced_at: nil).count,
        current: by_status.current(request_today).count, past_due: by_status.past_due(request_today).count, archived: by_status.archived.count }
    end

    # A quote due date is Deere's: the RFQ list's tabs, cards and archive use today at Deere (US Central), whatever day
    # the browser sends.
    def request_today
      Rfq.deere_today
    end

    # { rfq id => { lines:, without_drawing:, not_downloaded:, not_checked:, requested:, quote:, nq: } } of the listed
    # quote lines (quote / nq: parts decided Quote / NQ, point 6; not_downloaded: JDSN has a drawing but no file is in
    # the app yet; not_checked: drawing not read yet), so "All drawings received" is said only when every part has its file.
    def line_counts(ids)
      no_file = "NOT EXISTS (SELECT 1 FROM rfq_drawings d WHERE d.rfq_line_id = rfq_lines.id)"
      RfqLine.listed.where(rfq_id: ids).group(:rfq_id)
             .pluck(:rfq_id, Arel.sql("count(*)"), Arel.sql("count(*) FILTER (WHERE drawing_status = 'none')"),
                    Arel.sql("count(*) FILTER (WHERE drawing_status = 'found' AND #{no_file})"),
                    Arel.sql("count(*) FILTER (WHERE drawing_status = 'unknown')"),
                    Arel.sql("count(*) FILTER (WHERE comment_status IN ('queued', 'posted'))"),
                    Arel.sql("count(*) FILTER (WHERE decision = 'quote')"), Arel.sql("count(*) FILTER (WHERE decision = 'nq')"))
             .to_h do |id, lines, none, not_downloaded, not_checked, requested, quote, nq|
               [ id, { lines: lines, without_drawing: none, not_downloaded: not_downloaded, not_checked: not_checked,
                       requested: requested, quote: quote, nq: nq } ]
             end
    end

    # Why a SASH PN typed by hand cannot be used, or nil: it must not show the Deere part number (suppliers would see it),
    # and it must not be another Deere part's SASH PN already (on any RFQ, or in Products).
    def manual_number_problem(line, number)
      return "A SASH PN has letters, digits and - only (at most 40)." unless number.match?(/\A[A-Z0-9-]{2,40}\z/)

      deere = SashPartNumber.problem(number, line.part_number)
      return "The SASH PN must be SASH's own number: #{deere}." if deere

      other = Rfqs::SashNumbers.taken_by(number, line.part_number)
      "#{number} is already the SASH PN of #{other}: each part needs its own number." if other
    end

    # A day param ("2027-01-19"): nil when blank or not a day.
    def day_param(name)
      Date.iso8601(params[name].to_s)
    rescue Date::Error
      nil
    end

    # The Log's values of a working sheet edit (Rfqs::ChangeLog#line_updated): the commodity letter, the online price
    # (with its currency and where it came from), the quoted supplier's name, the weight, the supplier's price and the
    # comment, before and after, when they changed.
    def log_values(line)
      changed = line.previous_changes
      values = {}
      values[:commodity_letter] = changed["commodity_letter"] if changed.key?("commodity_letter")
      if changed.keys.intersect?(%w[online_price price_currency price_source price_note])
        was = changed.key?("online_price") ? changed["online_price"].first : line.online_price
        values.merge!(online_price: [ was, line.online_price ].map { |v| v&.to_s("F") }, price_currency: line.price_currency, price_source: line.price_source)
      end
      if (pair = changed["quoted_vendor_id"])
        names = Vendor.where(id: pair.compact).pluck(:id, :name).to_h
        values[:quoted_vendor] = pair.map { |id| id && names[id] }
      end
      # 25 Dec feedback: the weight with its source, the supplier's price with its currency and the comment, as text.
      before = ->(field) { changed.key?(field) ? changed[field].first : line[field] }
      if changed.keys.intersect?(%w[weight weight_unit weight_source weight_url])
        values[:weight] = [ weight_text(before.("weight"), before.("weight_unit"), before.("weight_source")),
                            weight_text(line.weight, line.weight_unit, line.weight_source) ]
      end
      if changed.keys.intersect?(%w[supplier_price supplier_price_currency])
        values[:supplier_price] = [ [ before.("supplier_price"), before.("supplier_price_currency") ], [ line.supplier_price, line.supplier_price_currency ] ]
                                  .map { |price, currency| price && "#{Serializers.qty(price)} #{currency}".strip }
      end
      values[:internal_comment] = changed["internal_comment"].map { |text| text&.truncate(300) } if changed.key?("internal_comment")
      values
    end

    # "1.2 kg (shop.deere.com)" for the Log; nil without a weight.
    def weight_text(value, unit, source)
      value && "#{Serializers.qty(value)} #{unit}#{" (#{source})" if source}"
    end

    # A weight typed on the working sheet (point 1, 25 Dec): a number with its unit, the website it came from and the
    # link to the page (optional; "https://" is added when left out). A blank weight takes it off, so the next Deere
    # shop lookup may fill it again. Returns the problem, or nil when assigned.
    def assign_typed_weight(line)
      value = decimal_param(:weight)
      return "The weight must be a number more than 0." if value == :invalid || value&.zero?

      if value.nil?
        line.assign_attributes(weight: nil, weight_unit: nil, weight_source: nil, weight_url: nil, weight_entered_by: nil, weight_at: nil)
        return nil
      end
      unit = params[:weight_unit].to_s.strip.downcase
      return "Choose the weight's unit (#{RfqLine::WEIGHT_UNITS.join(', ')})." unless RfqLine::WEIGHT_UNITS.include?(unit)

      source = params[:weight_source].to_s.squish.first(100).presence
      return "Say which website the weight came from." unless source

      url = params[:weight_url].to_s.strip.presence
      url = "https://#{url}" if url && !url.match?(%r{\Ahttps?://}i)
      return "The link must be a web address (https://…)." if url && !web_address?(url)

      line.assign_attributes(weight: value, weight_unit: unit, weight_source: source, weight_url: url)
      line.assign_attributes(weight_entered_by: current_user, weight_at: Time.current) if line.changed.intersect?(%w[weight weight_unit weight_source weight_url])
      nil
    end

    def web_address?(url)
      uri = URI.parse(url)
      uri.is_a?(URI::HTTP) && uri.host.present? && url.length <= 1000
    rescue URI::InvalidURIError
      false
    end

    # A decimal param: nil when blank, :invalid when not a number of 0 or more.
    def decimal_param(name)
      raw = params[name].to_s.delete(",").strip
      return nil if raw.empty?

      value = BigDecimal(raw)
      value.negative? || value > 10**10 ? :invalid : value
    rescue ArgumentError
      :invalid
    end

    def line_json(l)
      { id: l.id, **decision_json(l), quote_number: l.quote_number, part_number: l.part_number, revision: l.revision, description: l.description, unit: l.unit,
        eau: l.eau && Serializers.qty(l.eau), usage: l.usage, moq: l.moq && Serializers.qty(l.moq), first_use_date: l.first_use_date, buyer: l.buyer,
        request_purpose: l.request_purpose, parts_usage_type: l.parts_usage_type, drawing_status: l.drawing_status, drawing_checked_at: l.drawing_checked_at,
        comment_status: l.comment_status, comment_requested_by: l.comment_requested_by&.name, comment_requested_at: l.comment_requested_at,
        comment_posted_at: l.comment_posted_at, comment_error: l.comment_error, popup_data: l.popup_data,
        drawings: l.drawings.sort_by(&:filename).map { |d| { id: d.id, filename: d.filename, byte_size: d.byte_size, downloaded_at: d.downloaded_at,
                                                             sanitise_status: d.sanitise_status, sanitise_warnings: d.sanitise_warnings,
                                                             sanitised_filename: d.sanitised_filename, sanitised_by: d.sanitised_by&.name, sanitised_at: d.sanitised_at,
                                                             standards: d.drawing_standards.sort_by(&:id).map { |ds| { id: ds.id, reference: ds.reference, requirement: ds.requirement, status: ds.rfq_standard&.status, drawing_practice: ds.rfq_standard&.drawing_practice? || false, has_file: ds.rfq_standard&.file&.attached? || false } } } },
        commodity_letter: l.commodity_letter, commodity_manual: l.commodity_manual, sash_pn: l.sash_pn, sash_pn_source: l.sash_pn_source,
        sash_pn_note: l.sash_pn_note, sash_pn_problem: l.sash_pn.present? ? SashPartNumber.problem(l.sash_pn, l.part_number) : nil,
        shop_url: l.shop_url, shop_description: l.shop_description, shop_checked_at: l.shop_checked_at,
        has_image: l.shop_image.attached?, online_price: Serializers.qty(l.online_price), price_currency: l.price_currency, price_source: l.price_source,
        price_note: l.price_note, price_entered_by: l.price_entered_by&.name, price_entered_at: l.price_entered_at, price_looked_up_at: l.price_looked_up_at,
        price_origin: price_origin(l), **feedback_columns_json(l),
        value: Serializers.qty(l.value&.round(2)), sash_moq: Serializers.qty(l.sash_moq), **sash_price_json(l),
        sash_tooling_cost: Serializers.qty(l.sash_tooling_cost), sash_entered_by: l.sash_entered_by&.name, sash_entered_at: l.sash_entered_at,
        **supplier_json(l), other_rfqs: (@other_rfqs ||= Rfqs::OtherRfqs.call([ l ], today: request_today))[l.id] || [] }
    end

    # Online price (point 4, 25 Dec): "entered" when a person typed it (price_entered_by), "looked_up" when the Deere
    # shop lookup filled it (Rfqs::ShopPrice), nil without a price. A typed price keeps the time of the last lookup that
    # found none, so the time alone does not say who gave the price.
    def price_origin(line)
      return nil unless line.online_price
      return "entered" if line.price_entered_by_id

      "looked_up" if line.price_looked_up_at && RfqLine::LOOKED_UP_SOURCES.include?(line.price_source)
    end

    # The working sheet's columns from the 25 Dec feedback: the weight with its source (point 1; weight_entered_by empty:
    # from the Deere shop), the supplier's price (2a), the internal comment (2e) and our current invoice rate with its
    # customer (point 5, Rfqs::SashPrice.invoice_rates; internal only, never in anything sent to a supplier).
    def feedback_columns_json(line)
      rate = (@invoice_rates ||= Rfqs::SashPrice.invoice_rates([ line.part_number ], entity: line.rfq.entity))[line.part_number]
      { weight: Serializers.qty(line.weight), weight_unit: line.weight_unit, weight_source: line.weight_source, weight_url: line.weight_url,
        weight_entered_by: line.weight_entered_by&.name, weight_at: line.weight_at,
        supplier_price: Serializers.qty(line.supplier_price), supplier_price_currency: line.supplier_price_currency,
        supplier_price_by: line.supplier_price_by&.name, supplier_price_at: line.supplier_price_at,
        internal_comment: line.internal_comment, internal_comment_by: line.internal_comment_by&.name, internal_comment_at: line.internal_comment_at,
        invoice_rate: rate && rate.except(:source).merge(price: Serializers.qty(rate[:price])) }
    end

    # Points 11 and 12: the quoted supplier (picked next to Price), the suppliers the part was sent to (latest first) and
    # our last quote of the exact same Deere PN on another RFQ (Rfqs::LastQuotes).
    def supplier_json(line)
      last = (@last_quotes ||= Rfqs::LastQuotes.call([ line ]))[line.id]
      { quoted_vendor_id: line.quoted_vendor_id, quoted_vendor_name: line.quoted_vendor&.name,
        supplier_sends: line.supplier_sends.sort_by(&:sent_at).reverse.map { |s| { vendor_id: s.vendor_id, vendor_name: s.vendor.name, sent_at: s.sent_at, sent_by: s.sent_by&.name } },
        last_quote: last && last.merge(price: Serializers.qty(last[:price])) }
    end

    # SASH's Price: as typed in, else from the part's latest invoice or the Product table (Rfqs::SashPrice), with where it
    # came from (`sash_price_source`: entered / invoice / product, nil when there is none).
    def sash_price_json(line)
      return { sash_price: Serializers.qty(line.sash_price), sash_price_source: { source: "entered" } } if line.sash_price

      found = (@sash_prices ||= Rfqs::SashPrice.call([ line.part_number ], entity: line.rfq.entity))[line.part_number]
      { sash_price: found && Serializers.qty(found[:price]),
        sash_price_source: found && found.except(:price) }
    end

    def detail_json(rfq)
      lines = rfq.lines.listed.includes(:comment_requested_by, :price_entered_by, :decision_by, :sash_entered_by, :quoted_vendor, :weight_entered_by, :supplier_price_by, :internal_comment_by, { supplier_sends: %i[vendor sent_by] }, shop_image_attachment: :blob, drawings: [ { file_attachment: :blob }, { drawing_standards: { rfq_standard: { file_attachment: :blob } } } ])
                 .order(:quote_number)
      @line_counts = line_counts([ rfq.id ])
      @sash_prices = Rfqs::SashPrice.call(lines.map(&:part_number), entity: rfq.entity)
      @invoice_rates = Rfqs::SashPrice.invoice_rates(lines.map(&:part_number), entity: rfq.entity)
      @last_quotes = Rfqs::LastQuotes.call(lines.to_a)
      @other_rfqs = Rfqs::OtherRfqs.call(lines.to_a, today: request_today) # point 6: the same Deere part on other RFQs
      rfq_json(rfq, RfqDump.latest_by_entity.values.map(&:id)).merge(
        line_items_file: rfq.line_items_file.attached? ? rfq.line_items_file.filename.to_s : nil,
        comment_text: JdsnRfqPortal::NO_DRAWING_COMMENT, price_sources: RfqLine::PRICE_SOURCES,
        lines: lines.map { |l| line_json(l) }
      )
    end

    # Quote / NQ of a part (point 6): who chose it and when; auto = made NQ because the due date passed undecided.
    def decision_json(line)
      { decision: line.decision, decision_by: line.decision_by&.name, decision_at: line.decision_at, decision_auto: line.decision_auto }
    end

    # Quote submitted (point 7): who last changed it (to Y or N) and when, and whether this user may undo it now.
    def quote_change_json(rfq)
      { quote_submitted_changed_at: rfq.quote_submitted_changed_at, quote_submitted_changed_by: rfq.quote_submitted_changed_by&.name,
        quote_submitted_can_undo: quote_undo?(rfq) }
    end

    # Points 5 and 6: archived (and when), the day the RFQ arrived (first seen in a dump; reminders count from it) and the
    # day the last Quote / NQ reminder went.
    def archive_json(rfq)
      { archived_at: rfq.archived_at, arrived_on: rfq.arrived_on, decision_reminded_on: rfq.decision_reminded_on }
    end

    # Point 7: a Quote submitted change keeps who and when, and the value before it for Undo (#undo_quote_submitted).
    # Submitted by / at stay those of the Y: who said the quote went to Deere. Setting the value it already has changes
    # nothing.
    def change_quote_submitted(rfq, submitted)
      return if submitted == rfq.quote_submitted

      now = Time.current
      before = rfq.slice(:quote_submitted, :quote_submitted_at, :quote_submitted_by_id, :quote_submitted_changed_at, :quote_submitted_changed_by_id)
      rfq.assign_attributes(quote_submitted_undo: before.transform_values { |v| v.respond_to?(:iso8601) ? v.iso8601(6) : v },
                            quote_submitted: submitted, quote_submitted_at: submitted ? now : nil, quote_submitted_by: submitted ? current_user : nil,
                            quote_submitted_changed_at: now, quote_submitted_changed_by: current_user)
    end

    # The current user made the last Quote submitted change, less than UNDO_MINUTES ago, and it was not undone yet.
    def quote_undo?(rfq)
      rfq.quote_submitted_undo.present? && rfq.quote_submitted_changed_by_id == current_user&.id &&
        rfq.quote_submitted_changed_at.present? && rfq.quote_submitted_changed_at > UNDO_MINUTES.minutes.ago
    end

    def rfq_json(rfq, latest_ids)
      { id: rfq.id, entity: rfq.entity, entity_label: Rfq.entity_label(rfq.entity), rfq_number: rfq.rfq_number, description: rfq.description,
        program: rfq.program, part_numbers: rfq.part_numbers, parts_cut_short: Rfqs::DumpImport.parts_cut_short?(rfq.row_data), units: rfq.units, rfq_type: rfq.rfq_type, request_purpose: rfq.request_purpose,
        quote_status: rfq.quote_status, due_date: rfq.due_date, previous_due_date: rfq.previous_due_date, due_date_changed_at: rfq.due_date_changed_at,
        part_category: rfq.part_category, quote_submitted: rfq.quote_submitted, quote_submitted_at: rfq.quote_submitted_at,
        quote_submitted_by: rfq.quote_submitted_by&.name, **quote_change_json(rfq), **archive_json(rfq), tab: tab_of(rfq), open: rfq.open, closed_at: rfq.closed_at,
        new: rfq.open && latest_ids.include?(rfq.new_in_dump_id), due_changed: rfq.open && latest_ids.include?(rfq.due_changed_in_dump_id),
        first_seen_at: rfq.created_at, row_data: rfq.row_data, details_synced_at: rfq.details_synced_at, details_error: rfq.details_error, no_quote: rfq.details_error.to_s.start_with?(Rfqs::DueDates::NO_QUOTE),
        line_counts: @line_counts&.[](rfq.id) || { lines: 0, without_drawing: 0, requested: 0 } }
    end

    def dump_json(dump)
      { id: dump.id, entity: dump.entity, source: dump.source, filename: dump.original_filename, created_at: dump.created_at,
        uploaded_by: dump.uploaded_by&.name, rfqs: dump.rfqs_count, new: dump.new_count, due_changed: dump.due_changed_count, closed: dump.closed_count }
    end

    def sync_json
      status = RfqSync.status
      status.merge("running" => status["state"] == "running" && PortalSync.running?, "otp" => OtpHandoff.request(JdsnRfqPortal::OTP_KEY)&.except("label"),
                   "not_read" => RfqSync.not_read(status), "last_synced" => RfqSync.last_synced,
                   "session_expired_at" => JdsnKeepAliveJob.expired_at)
    end
  end
end
