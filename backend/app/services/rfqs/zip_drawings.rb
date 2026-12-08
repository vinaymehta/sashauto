require "zip"

module Rfqs
  # Some RFQs carry their drawings as one zip on one quote line (RFQ 622953 "Hardware Drawings.zip": 28 PDFs), so the
  # other lines' pop-ups show no attached file. A line whose part has its PDF in such a zip has a drawing: that PDF is
  # given to the line as its own drawing (drawing_status "found"), so it is sanitised like any other and no "no drawing"
  # comment is asked for it (SOP Part B step 6 is only for a part that really has none).
  #
  #   Rfqs::ZipDrawings.call(rfq)  # => number of lines given a drawing from a zip
  class ZipDrawings
    def self.call(rfq)
      new(rfq).call
    end

    def initialize(rfq)
      @rfq = rfq
    end

    def call
      # Also the line the zip itself is on: a zip cannot be sanitised, its own PDF can.
      lines = @rfq.lines.listed.includes(drawings: { file_attachment: :blob }).select do |line|
        line.drawing_status == "none" || (line.drawings.any? && line.drawings.all? { |d| d.file.content_type.to_s.include?("zip") })
      end
      return 0 if lines.empty?

      entries = zip_pdfs
      return 0 if entries.empty?

      lines.count do |line|
        name, data = entries.find { |entry_name, _| match?(entry_name, line.part_number) }
        next false unless name

        filename = File.basename(name).first(255)
        drawing = line.drawings.find_or_initialize_by(filename: filename)
        unless drawing.persisted? && drawing.file.attached?
          drawing.update!(byte_size: data.bytesize, checksum: Digest::SHA256.hexdigest(data), downloaded_at: Time.current)
          drawing.file.attach(io: StringIO.new(data), filename: filename, content_type: "application/pdf")
        end
        line.update!(drawing_status: "found", comment_status: line.comment_status == "queued" ? nil : line.comment_status)
        true
      end
    end

    private

    # [[entry name, PDF bytes]] of every zip drawing on the RFQ.
    def zip_pdfs
      RfqDrawing.joins(:rfq_line).where(rfq_lines: { rfq_id: @rfq.id }).flat_map do |drawing|
        next [] unless drawing.file.attached? && drawing.file.content_type.to_s.include?("zip")

        found = []
        Zip::File.open_buffer(drawing.file.download) do |zip|
          zip.each { |e| found << [ e.name, e.get_input_stream.read ] if e.file? && e.name.downcase.end_with?(".pdf") }
        end
        found
      rescue Zip::Error
        []
      end
    end

    # The part number (without JX) as a whole token of the file name: "R85169" matches "R85169_A.pdf", not "R851690.pdf".
    def match?(entry_name, part_number)
      core = part_number.to_s.upcase.sub(/\AJX/, "")
      return false if core.length < 4

      File.basename(entry_name).upcase.match?(/(?<![A-Z0-9])#{Regexp.escape(core)}(?![0-9])/)
    end
  end
end
