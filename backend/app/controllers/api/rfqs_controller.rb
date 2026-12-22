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

    def index
      scope = Rfq.all
      entity = Rfq::ENTITY_KEYS.include?(params[:entity]) ? params[:entity] : nil
      scope = scope.where(entity: entity) if entity
      scope = case params[:status]
      when "closed" then scope.where(open: false)
      when "all" then scope
      else scope.open
      end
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
      if (q = params[:q].to_s.strip.first(100)).present?
        term = "%#{Rfq.sanitize_sql_like(q)}%"
        scope = scope.where("rfqs.rfq_number ILIKE :t OR rfqs.description ILIKE :t OR rfqs.program ILIKE :t OR rfqs.part_category ILIKE :t " \
                            "OR array_to_string(rfqs.part_numbers, ' ') ILIKE :t", t: term)
      end
      scope, sort, direction = apply_sort(scope.includes(:quote_submitted_by), SORTS, default: "due_date")
      rfqs, meta = paginate(scope)
      @line_counts = line_counts(rfqs.map(&:id))
      render json: { data: rfqs.map { |r| rfq_json(r, latest_ids) }, meta: meta.merge(sort: sort, direction: direction, counts: counts(entity, latest_ids)),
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

      count = lines.update_all(comment_status: "queued", comment_requested_by_id: current_user.id, comment_requested_at: Time.current,
                               comment_error: nil, updated_at: Time.current)
      audit("rfq.drawing_comment_confirmed", subject: rfq, rfq_number: rfq.rfq_number, quote_numbers: rfq.lines.where(id: ids).pluck(:quote_number),
                                             comment: JdsnRfqPortal::NO_DRAWING_COMMENT)
      started = !PortalSync.running?
      if started
        RfqSync.write(state: "queued", trigger: "manual", by: current_user.name, requested_at: Time.current, scope: "details")
        RfqSyncJob.perform_later("manual", current_user.id, [ rfq.id ])
      end
      render json: { data: detail_json(rfq.reload), queued: count, started: started }
    end

    # POST /api/rfqs/:id/cancel_request { line_id }: takes back a confirmed comment not posted yet.
    def cancel_request
      rfq = Rfq.find(params[:id])
      line = rfq.lines.find_by!(id: params[:line_id], comment_status: "queued")
      line.update!(comment_status: nil, comment_requested_by: nil, comment_requested_at: nil)
      audit("rfq.drawing_comment_cancelled", subject: rfq, rfq_number: rfq.rfq_number, quote_number: line.quote_number)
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
      audit("rfq.drawing_sanitised", subject: rfq, rfq_number: rfq.rfq_number, part_number: drawing.rfq_line.part_number,
                                     warnings: drawing.sanitise_warnings.size)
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

      ds.update!(requirement: text.presence)
      # The drawing needs sanitising again to carry the new note.
      drawing = ds.rfq_drawing
      drawing.update!(sanitise_status: "none") if drawing.sanitise_status.in?(%w[ready approved])
      audit("rfq.requirement_edited", subject: rfq, rfq_number: rfq.rfq_number, reference: ds.reference)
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
    # `price_currency`, `price_source`, `price_note`) and SASH's `sash_moq`, `sash_price`, `sash_tooling_cost`.
    def update_line
      rfq = Rfq.find(params[:id])
      line = rfq.lines.find(params[:line_id])
      number_was = line.sash_pn
      if params.key?(:commodity_letter)
        letter = params[:commodity_letter].to_s.strip.upcase
        return render_error("No commodity letter #{letter}: add it under Commodity letters first.", :unprocessable_content) if letter.present? && !RfqCommodity.exists?(letter: letter)

        line.assign_attributes(commodity_letter: letter.presence, commodity_manual: letter.present?)
        line.sash_pn_source = nil if line.sash_pn_source == "manual"
      end
      if params.key?(:sash_pn)
        number = params[:sash_pn].to_s.upcase.gsub(/\s+/, "")
        if number.empty?
          line.assign_attributes(sash_pn: nil, sash_pn_source: nil)
        else
          problem = manual_number_problem(line, number)
          return render_error(problem, :unprocessable_content) if problem

          line.assign_attributes(sash_pn: number, sash_pn_source: "manual")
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
      %i[sash_moq sash_price sash_tooling_cost].each do |field|
        next unless params.key?(field)

        value = decimal_param(field)
        return render_error("#{field.to_s.delete_prefix('sash_').humanize} must be a number of 0 or more.", :unprocessable_content) if value == :invalid

        line[field] = value
      end
      return render_error(line.errors.full_messages.to_sentence, :unprocessable_content) unless line.save

      changes = line.previous_changes.except("updated_at").keys
      Rfqs::SashNumbers.call([ line ])
      resanitise(line.reload) if line.sash_pn != number_was
      audit("rfq.line_updated", subject: rfq, rfq_number: rfq.rfq_number, quote_number: line.quote_number, changes: changes,
                                sash_pn: [ number_was, line.sash_pn ])
      render json: { data: line_json(line.reload) }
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
      if params.key?(:quote_submitted)
        submitted = ActiveModel::Type::Boolean.new.cast(params[:quote_submitted]) == true
        rfq.assign_attributes(quote_submitted: submitted, quote_submitted_at: submitted ? Time.current : nil,
                              quote_submitted_by: submitted ? current_user : nil)
      end
      return render_error(rfq.errors.full_messages.to_sentence, :unprocessable_content) unless rfq.save

      audit("rfq.updated", subject: rfq, rfq_number: rfq.rfq_number, changes: rfq.previous_changes.slice("part_category", "quote_submitted"))
      render json: { data: rfq_json(rfq, RfqDump.latest_by_entity.values.map(&:id)) }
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

    # POST /api/rfqs/sync/otp { code }: the SMS code the sync waits for at Deere's OTP screen (the same box as the John
    # Deere sync popup's: one Deere account, one code).
    def otp
      code = params[:code].to_s.gsub(/\s+/, "")
      return render_error("Enter the code from the SMS.", :unprocessable_content) if code.empty?
      return render_error("The code is too long.", :unprocessable_content) if code.length > 20
      unless OtpHandoff.request(SecurePortal::OTP_KEY)&.dig("status") == "waiting" && OtpHandoff.submit(SecurePortal::OTP_KEY, code)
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

    def counts(entity, latest_ids)
      base = Rfq.open
      base = base.where(entity: entity) if entity
      { open: base.count, new: base.where(new_in_dump_id: latest_ids).count, due_changed: base.where(due_changed_in_dump_id: latest_ids).count,
        due_soon: base.where(quote_submitted: false, due_date: request_today..(request_today + DUE_SOON_DAYS)).count,
        not_submitted: base.where(quote_submitted: false).count, closed: (entity ? Rfq.where(entity: entity) : Rfq).where(open: false).count,
        no_drawing: base.where(id: RfqLine.without_drawing.select(:rfq_id)).count, no_details: base.where(details_synced_at: nil).count }
    end

    # { rfq id => { lines:, without_drawing:, requested: } } of the listed quote lines.
    def line_counts(ids)
      RfqLine.listed.where(rfq_id: ids).group(:rfq_id)
             .pluck(:rfq_id, Arel.sql("count(*)"), Arel.sql("count(*) FILTER (WHERE drawing_status = 'none')"),
                    Arel.sql("count(*) FILTER (WHERE comment_status IN ('queued', 'posted'))"))
             .to_h { |id, lines, none, requested| [ id, { lines: lines, without_drawing: none, requested: requested } ] }
    end

    # The part's SASH PN changed (a letter or number chosen on the sheet): a sanitised drawing made under the old number
    # carries it in its name and title block, so it is taken back and sanitised again with the new one (a failure leaves
    # it not sanitised, with the reasons, as the automatic run does).
    def resanitise(line)
      line.drawings.where.not(sanitised_filename: nil).find_each do |drawing|
        drawing.sanitised_file.purge if drawing.sanitised_file.attached?
        drawing.update!(sanitise_status: "none", sanitised_filename: nil, sanitised_at: nil)
        next if line.sash_pn.blank?

        begin
          Rfqs::SanitiseDrawing.call(drawing, by: current_user)
        rescue StandardError => e
          Rails.logger.warn("RFQ drawing #{drawing.id} not sanitised again: #{e.message}")
        end
      end
    end

    # Why a SASH PN typed by hand cannot be used, or nil: it must not show the Deere part number (suppliers would see it).
    def manual_number_problem(line, number)
      return "A SASH PN has letters, digits and - only (at most 40)." unless number.match?(/\A[A-Z0-9-]{2,40}\z/)

      deere = SashPartNumber.problem(number, line.part_number)
      "The SASH PN must be SASH's own number: #{deere}." if deere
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
      { id: l.id, quote_number: l.quote_number, part_number: l.part_number, revision: l.revision, description: l.description, unit: l.unit,
        eau: l.eau && Serializers.qty(l.eau), usage: l.usage, moq: l.moq && Serializers.qty(l.moq), first_use_date: l.first_use_date, buyer: l.buyer,
        request_purpose: l.request_purpose, parts_usage_type: l.parts_usage_type, drawing_status: l.drawing_status, drawing_checked_at: l.drawing_checked_at,
        comment_status: l.comment_status, comment_requested_by: l.comment_requested_by&.name, comment_requested_at: l.comment_requested_at,
        comment_posted_at: l.comment_posted_at, comment_error: l.comment_error, popup_data: l.popup_data,
        drawings: l.drawings.sort_by(&:filename).map { |d| { id: d.id, filename: d.filename, byte_size: d.byte_size, downloaded_at: d.downloaded_at,
                                                             sanitise_status: d.sanitise_status, sanitise_warnings: d.sanitise_warnings,
                                                             sanitised_filename: d.sanitised_filename, sanitised_by: d.sanitised_by&.name, sanitised_at: d.sanitised_at,
                                                             standards: d.drawing_standards.sort_by(&:id).map { |ds| { id: ds.id, reference: ds.reference, requirement: ds.requirement, status: ds.rfq_standard&.status, drawing_practice: ds.rfq_standard&.drawing_practice? || false, has_file: ds.rfq_standard&.file&.attached? || false } } } },
        commodity_letter: l.commodity_letter, commodity_manual: l.commodity_manual, sash_pn: l.sash_pn, sash_pn_source: l.sash_pn_source,
        sash_pn_note: l.sash_pn_note, shop_url: l.shop_url, shop_description: l.shop_description, shop_checked_at: l.shop_checked_at,
        has_image: l.shop_image.attached?, online_price: Serializers.qty(l.online_price), price_currency: l.price_currency, price_source: l.price_source,
        price_note: l.price_note, price_entered_by: l.price_entered_by&.name, price_entered_at: l.price_entered_at,
        value: Serializers.qty(l.value&.round(2)), sash_moq: Serializers.qty(l.sash_moq), **sash_price_json(l),
        sash_tooling_cost: Serializers.qty(l.sash_tooling_cost) }
    end

    # SASH's Price: as typed in, else from the part's latest invoice or the Product table (Rfqs::SashPrice), with where it
    # came from (`sash_price_source`: entered / invoice / product, nil when there is none).
    def sash_price_json(line)
      return { sash_price: Serializers.qty(line.sash_price), sash_price_source: { source: "entered" } } if line.sash_price

      found = (@sash_prices ||= Rfqs::SashPrice.call([ line.part_number ]))[line.part_number]
      { sash_price: found && Serializers.qty(found[:price]),
        sash_price_source: found && found.except(:price) }
    end

    def detail_json(rfq)
      lines = rfq.lines.listed.includes(:comment_requested_by, :price_entered_by, shop_image_attachment: :blob, drawings: [ { file_attachment: :blob }, { drawing_standards: { rfq_standard: { file_attachment: :blob } } } ])
                 .order(:quote_number)
      @line_counts = line_counts([ rfq.id ])
      @sash_prices = Rfqs::SashPrice.call(lines.map(&:part_number))
      rfq_json(rfq, RfqDump.latest_by_entity.values.map(&:id)).merge(
        line_items_file: rfq.line_items_file.attached? ? rfq.line_items_file.filename.to_s : nil,
        comment_text: JdsnRfqPortal::NO_DRAWING_COMMENT, price_sources: RfqLine::PRICE_SOURCES,
        lines: lines.map { |l| line_json(l) }
      )
    end

    def rfq_json(rfq, latest_ids)
      { id: rfq.id, entity: rfq.entity, entity_label: Rfq.entity_label(rfq.entity), rfq_number: rfq.rfq_number, description: rfq.description,
        program: rfq.program, part_numbers: rfq.part_numbers, parts_cut_short: Rfqs::DumpImport.parts_cut_short?(rfq.row_data), units: rfq.units, rfq_type: rfq.rfq_type, request_purpose: rfq.request_purpose,
        quote_status: rfq.quote_status, due_date: rfq.due_date, previous_due_date: rfq.previous_due_date, due_date_changed_at: rfq.due_date_changed_at,
        part_category: rfq.part_category, quote_submitted: rfq.quote_submitted, quote_submitted_at: rfq.quote_submitted_at,
        quote_submitted_by: rfq.quote_submitted_by&.name, open: rfq.open, closed_at: rfq.closed_at,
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
      status.merge("running" => status["state"] == "running" && PortalSync.running?, "otp" => OtpHandoff.request(SecurePortal::OTP_KEY)&.except("label"))
    end
  end
end
