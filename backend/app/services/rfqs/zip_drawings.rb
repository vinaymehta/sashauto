require "zip"

module Rfqs
  # Some RFQs carry their drawings as one zip on one quote line (RFQ 622953 "Hardware Drawings.zip": 28 PDFs), so the
  # other lines' pop-ups show no attached file. A line whose part has its PDF in such a zip has a drawing: that PDF is
  # given to the line as its own drawing (drawing_status "found"), so it is sanitised like any other and no "no drawing"
  # comment is asked for it (SOP Part B step 6 is only for a part that really has none).
  #
  #   Rfqs::ZipDrawings.call(rfq)  # => number of lines given a drawing from a zip
  class ZipDrawings
    # `log`: the drawings given or changed go in the RFQ's Log (Rfqs::SyncLog); not on an RFQ's first read, which the
    # Log names once.
    def self.call(rfq, log: true)
      new(rfq, log: log).call
    end

    # The PDF names (file name only) inside the RFQ's zip drawings: drawings that came out of a zip, not a pop-up.
    def self.entry_names(rfq)
      new(rfq).send(:zip_pdfs).to_set { |name, _data| File.basename(name).first(255) }
    end

    # The PDF names (file name only) inside one zip's bytes; none when it is not a readable zip.
    def self.pdf_names(data)
      pdfs_in(data).to_set { |name, _data| File.basename(name).first(255) }
    end

    # [[entry name, PDF bytes]] in one zip's bytes.
    def self.pdfs_in(data)
      found = []
      Zip::File.open_buffer(data) do |zip|
        zip.each { |e| found << [ e.name, e.get_input_stream.read ] if e.file? && e.name.downcase.end_with?(".pdf") }
      end
      found
    rescue Zip::Error
      []
    end

    def initialize(rfq, log: false)
      @rfq = rfq
      @log = log
    end

    def call
      entries = zip_pdfs
      return 0 if entries.empty?

      # A part without a drawing; the line the zip itself is on (a zip cannot be sanitised, its own PDF can); and a line
      # given a PDF from a zip before, so a new revision inside the zip replaces it (#save).
      names = entries.to_set { |name, _data| File.basename(name).first(255) }
      lines = @rfq.lines.listed.includes(drawings: { file_attachment: :blob }).select do |line|
        line.drawing_status == "none" ||
          line.drawings.any? { |d| d.file.attached? && d.file.content_type.to_s.include?("zip") } ||
          line.drawings.any? { |d| names.include?(d.filename) }
      end
      return 0 if lines.empty?

      lines.count do |line|
        # Every PDF of the part (a drawing of two sheets can be two files), not only the first.
        found = entries.select { |entry_name, _| match?(entry_name, line.part_number) }
        next false if found.empty?

        found.each { |name, data| save(line, File.basename(name).first(255), data) }
        line.update!(drawing_status: "found", comment_status: line.comment_status == "queued" ? nil : line.comment_status)
        true
      end
    end

    private

    # A PDF changed inside the zip: the stored copy is replaced and its sanitised copy goes (DetailsImport.unsanitise!).
    def save(line, filename, data)
      checksum = Digest::SHA256.hexdigest(data)
      drawing = line.drawings.find_or_initialize_by(filename: filename)
      return if drawing.persisted? && drawing.file.attached? && drawing.checksum == checksum

      changed = drawing.persisted? && drawing.file.attached?
      revised = changed && drawing.checksum != checksum
      was_sanitised = drawing.sanitise_status.in?(%w[ready approved])
      is_new = drawing.new_record?
      drawing.update!(byte_size: data.bytesize, checksum: checksum, downloaded_at: Time.current)
      drawing.file.attach(io: StringIO.new(data), filename: filename, content_type: "application/pdf")
      DetailsImport.unsanitise!(drawing) if changed
      return unless @log

      if revised
        SyncLog.record(@rfq, "drawing_revised", line: line, filename: filename, was_sanitised: was_sanitised, from_zip: true)
      elsif is_new
        SyncLog.record(@rfq, "drawing_new", line: line, filename: filename, from_zip: true)
      end
    end

    # [[entry name, PDF bytes]] of every zip drawing on the RFQ.
    def zip_pdfs
      RfqDrawing.joins(:rfq_line).where(rfq_lines: { rfq_id: @rfq.id }).flat_map do |drawing|
        next [] unless drawing.file.attached? && drawing.file.content_type.to_s.include?("zip")

        self.class.pdfs_in(drawing.file.download)
      rescue ActiveStorage::FileNotFoundError # attached in a transaction not committed yet: not stored yet
        []
      end
    end

    # The part number, with or without Deere's JX, as a whole token of the file name: "R85169" matches "R85169_A.pdf" and
    # "JXR85169_A.pdf", not "R851690.pdf" nor "R85169R_A.pdf" (part R85169R is another part).
    def match?(entry_name, part_number)
      core = part_number.to_s.upcase.sub(/\AJX/, "")
      return false if core.length < 4

      File.basename(entry_name).upcase.match?(/(?<![A-Z0-9])(?:JX)?#{Regexp.escape(core)}(?![A-Z0-9])/)
    end
  end
end
