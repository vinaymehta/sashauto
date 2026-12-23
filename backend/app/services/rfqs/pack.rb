module Rfqs
  # One RFQ's folder in the SOP's folder layout (Part C, per RFQ), written into a ZIP that Rfqs::FolderExport builds
  # (the whole "RFQs/" tree). For RFQ users only (internal: it holds the Deere originals and standards). Every file with
  # Deere's data is under INTERNAL (SASH feedback 22 Dec 2026, point 3); what may go to a supplier is the Supplier pack
  # (Rfqs::SupplierPack), never this one:
  #
  #   <prefix>/RFQ <n>/
  #     INTERNAL/
  #       RFQ <n> Quote Line Items.xlsx   the file downloaded from JDSN (Rfq#line_items_file; its own extension kept)
  #       RFQ <n> Working Sheet.xlsx      Rfqs::WorkingSheetExport (Deere PN next to SASH PN)
  #       01 Deere Original/              each drawing as downloaded (its stored file name; a zip stays a zip)
  #       02 JD Standards/                each downloaded Deere standard the drawings reference, once
  #     03 Sanitised/                     each sanitised drawing as <SASH PN>_<rev>.pdf (never the Deere PN)
  #
  # The folders are always there (a directory entry each), empty or not. A sanitised drawing goes in only when the
  # Supplier pack would take it (#add_sanitised). A name used twice in a folder gets " (2)", " (3)" … What was left out comes back as notes (what and
  # why, by position, no Deere PN) for the caller's README.txt.
  #
  # Reads only: the caller refreshes the SASH PNs first (Rfqs::SashNumbers) when it wants them current.
  #
  #   notes = Rfqs::Pack.new(rfq).write_into(zip, prefix: "RFQs/John Deere (JDSN)")
  class Pack
    INTERNAL = "INTERNAL".freeze
    ORIGINALS = "#{INTERNAL}/01 Deere Original".freeze
    STANDARDS = "#{INTERNAL}/02 JD Standards".freeze
    SANITISED = "03 Sanitised".freeze

    # "RFQ <n>": the RFQ's folder, the start of its files' names and the per-RFQ ZIP's name.
    def self.root_name(rfq)
      "RFQ #{safe(rfq.rfq_number)}"
    end

    def self.safe(name)
      name.to_s.tr("/\\", "--").gsub(/[[:cntrl:]]/, "").strip
    end

    def initialize(rfq)
      @rfq = rfq
      @name = self.class.root_name(rfq)
    end

    # Writes the RFQ's folder into an open Zip::OutputStream under `prefix` (folder: its name there, "RFQ <n>" unless the
    # caller had to make it unique). Returns the notes: what was left out and why.
    def write_into(zip, prefix: nil, folder: @name)
      @base = [ prefix.presence, folder ].compact.join("/")
      @notes = []
      @used = Hash.new { |h, k| h[k] = Set.new }
      lines = @rfq.lines.listed.order(:quote_number).includes(drawings: [ { file_attachment: :blob }, { sanitised_file_attachment: :blob },
                                                                          { drawing_standards: { rfq_standard: { file_attachment: :blob } } } ]).to_a
      drawings = lines.flat_map { |line| line.drawings.sort_by(&:id).map { |d| [ line, d ] } }

      [ INTERNAL, ORIGINALS, STANDARDS, SANITISED ].each { |dir| zip.put_next_entry("#{@base}/#{dir}/") }
      add_line_items(zip)
      add_working_sheet(zip, lines)
      add_originals(zip, drawings)
      add_standards(zip, drawings)
      add_sanitised(zip, drawings)
      @notes
    end

    private

    def add_line_items(zip)
      file = @rfq.line_items_file
      return @notes << "Quote Line Items: not downloaded from JDSN yet (get the details from JDSN)." unless file.attached?

      ext = File.extname(file.filename.to_s).presence || ".xlsx"
      add_file(zip, INTERNAL, "#{@name} Quote Line Items#{ext}", file, "Quote Line Items")
    end

    def add_working_sheet(zip, lines)
      return @notes << "Working Sheet: the RFQ has no parts yet (get the details from JDSN)." if lines.empty?

      add(zip, INTERNAL, "#{@name} Working Sheet.xlsx", WorkingSheetExport.call(@rfq))
    end

    def add_originals(zip, drawings)
      drawings.each_with_index do |(_line, drawing), i|
        next @notes << "drawing #{i + 1}: original file missing." unless drawing.file.attached?

        add_file(zip, ORIGINALS, drawing.filename.presence || drawing.file.filename, drawing.file, "drawing #{i + 1} (original)")
      end
    end

    def add_standards(zip, drawings)
      seen = Set.new
      drawings.each_with_index do |(_line, drawing), i|
        drawing.drawing_standards.each do |ds|
          standard = ds.rfq_standard
          next if standard.nil? || standard.drawing_practice? || standard.status == "drawing_practice" || !seen.add?(standard.id)

          if standard.file.attached?
            add_file(zip, STANDARDS, standard.file.filename, standard.file, "standard #{standard.code}")
          else
            @notes << "standard #{standard.code} (first referenced by drawing #{i + 1}): not downloaded (#{standard.status.tr('_', ' ')})."
          end
        end
      end
    end

    # Only what the Supplier pack would take (03 Sanitised is outside INTERNAL): a clean copy (ready), under the part's
    # current SASH PN, newer than Deere's file. Anything else is left out with a note.
    def add_sanitised(zip, drawings)
      drawings.each_with_index do |(line, drawing), i|
        if line.sash_pn.blank?
          @notes << "drawing #{i + 1}: no SASH part number yet, so no sanitised drawing."
        elsif SashPartNumber.problem(line.sash_pn, line.part_number)
          @notes << "drawing #{i + 1}: its SASH part number shows the Deere number, so no sanitised drawing."
        elsif !SupplierPack::SANITISED.include?(drawing.sanitise_status) || !drawing.sanitised_file.attached?
          @notes << "drawing #{i + 1}: not sanitised yet."
        elsif (why = SupplierPack.stale_reason(line, drawing))
          @notes << "drawing #{i + 1}: left out, #{why.sub(/ \([^)]*\)/, '')}"
        else
          name = [ line.sash_pn, line.revision.to_s.strip.presence ].compact.join("_")
          add_file(zip, SANITISED, "#{name}.pdf", drawing.sanitised_file, "drawing #{i + 1} (sanitised)")
        end
      end
    end

    # A stored file, read whole before its entry is started (one file in memory at a time), so a file missing from
    # storage leaves no empty entry, only a note.
    def add_file(zip, folder, name, attachment, what)
      data = attachment.download
    rescue ActiveStorage::FileNotFoundError
      @notes << "#{what}: the file is missing from storage."
    else
      add(zip, folder, name, data)
    end

    # One file under the RFQ's folder; a name already used in its folder gets " (2)", " (3)" …
    def add(zip, folder, name, data)
      name = self.class.safe(name).presence || "file"
      base, ext = File.basename(name, ".*"), File.extname(name)
      candidate, n = name, 1
      candidate = "#{base} (#{n += 1})#{ext}" until @used[folder].add?(candidate.downcase)
      zip.put_next_entry([ @base, folder.presence, candidate ].compact.join("/"))
      zip.write(data)
    end
  end
end
