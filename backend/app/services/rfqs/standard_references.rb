require "open3"
require "tmpdir"

module Rfqs
  # The Deere standards an RFQ drawing references (SOP Part F, "Deere standards on the drawing": JDM H30, JDS-G113,
  # JDH 612 …), read from the drawing's invisible text layer (Creo drawings draw their lettering as lines; their text
  # layer is still there for search). Each reference is recorded against the drawing (RfqDrawingStandard), and every
  # standard is kept once (RfqStandard, "pending" until JdsnStandardsPortal downloads it).
  #
  #   Rfqs::StandardReferences.call(pdf_bytes)   # => [["JDM H30", "JDM H30"], ["JDS-G113", "JDS G113"]] (as written, code)
  #   Rfqs::StandardReferences.link!(drawing)    # => the drawing's RfqStandards
  class StandardReferences
    # A JDSN prefix is JD and one to three letters (JDM, JDS, JDH, JDQ, JDPX …), then the standard's code.
    # No word boundary before JD: Creo text layers run cells together ("2026-10-01JDS-G113").
    REFERENCE = /(?<![A-Z])(JD[A-Z]{1,3})[ \t-]*([A-Z]{0,3}-?\d{1,5}[A-Z]?)\b/

    def self.call(pdf_data)
      text = Dir.mktmpdir("standards") do |dir|
        path = File.join(dir, "drawing.pdf")
        File.binwrite(path, pdf_data)
        out, _err, status = Open3.capture3("pdftotext", "-layout", path, "-")
        status.success? ? out : ""
      end
      text.upcase.scan(REFERENCE).filter_map do |prefix, code|
        written = "#{prefix} #{code}"
        normalized = RfqStandard.normalize(written)
        [ written, normalized ] if normalized
      end.uniq(&:last)
    end

    def self.link!(drawing)
      return [] unless drawing.file.attached?

      found = if drawing.file.content_type.to_s.include?("zip")
                pdfs_in_zip(drawing.file.download).flat_map { |pdf| call(pdf) }.uniq(&:last)
              else
                call(drawing.file.download)
              end
      found.map do |written, code|
        standard = RfqStandard.create_with(prefix: RfqStandard.prefix_of(code)).find_or_create_by!(code: code)
        RfqDrawingStandard.create_with(reference: written).find_or_create_by!(rfq_drawing: drawing, rfq_standard: standard)
        standard
      end
    rescue ActiveRecord::RecordNotUnique
      retry # two runs linking the same standard at once: the second finds the first's row
    end

    # A drawing attachment can be a zip of drawings (RFQ 622953 "Hardware Drawings.zip": 28 PDFs): their PDFs' bytes.
    def self.pdfs_in_zip(data)
      require "zip"
      pdfs = []
      Zip::File.open_buffer(data) do |zip|
        zip.each { |entry| pdfs << entry.get_input_stream.read if entry.file? && entry.name.downcase.end_with?(".pdf") }
      end
      pdfs
    rescue Zip::Error
      []
    end
  end
end
