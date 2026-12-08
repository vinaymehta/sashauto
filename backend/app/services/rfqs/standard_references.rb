require "open3"
require "tmpdir"

module Rfqs
  # The Deere standards an RFQ drawing references (SOP Part F, "Deere standards on the drawing": JDM H30, JDS-G113,
  # JDH 612 …), read from the drawing's invisible text layer (Creo drawings draw their lettering as lines; their text
  # layer is still there for search), or by OCR (tesseract) for a scanned drawing or a picture. Each reference is recorded against the drawing (RfqDrawingStandard), and every
  # standard is kept once (RfqStandard, "pending" until JdsnStandardsPortal downloads it).
  #
  #   Rfqs::StandardReferences.call(pdf_bytes)   # => [["JDM H30", "JDM H30"], ["JDS-G113", "JDS G113"]] (as written, code)
  #   Rfqs::StandardReferences.link!(drawing)    # => the drawing's RfqStandards
  class StandardReferences
    # A JDSN prefix is JD and one to three letters (JDM, JDS, JDH, JDQ, JDPX …), then the standard's code.
    # No word boundary before JD: Creo text layers run cells together ("2026-10-01JDS-G113").
    REFERENCE = /(?<![A-Z])(JD[A-Z]{1,3})[ \t-]*([A-Z]{0,3}-?\d{1,5}[A-Z]?)\b/

    # `image: true`: the data is a picture (JPEG/PNG drawing), read by OCR only.
    def self.call(data, image: false)
      text = Dir.mktmpdir("standards") do |dir|
        if image
          path = File.join(dir, "drawing.img")
          File.binwrite(path, data)
          ocr(path)
        else
          path = File.join(dir, "drawing.pdf")
          File.binwrite(path, data)
          out, _err, status = Open3.capture3("pdftotext", "-layout", path, "-")
          out = "" unless status.success?
          # A scanned drawing has no text layer: its first pages are read by OCR (tesseract) instead.
          if out.gsub(/\s/, "").size < 50
            Open3.capture3("pdftoppm", "-l", "3", "-r", "300", "-gray", "-png", path, File.join(dir, "page"))
            out = Dir[File.join(dir, "page*.png")].sort.map { |png| ocr(png) }.join("\n")
          end
          out
        end
      end
      # A revision-history row ("R WAS PAINT JDM F9T … 2007-10-15 E.WILLIAMS") says what the drawing used to require: skipped.
      current = text.upcase.lines.reject { |line| history?(line) }.join
      paint = current.scan(PAINT).map { |std, suffix| [ "JDM #{std}#{suffix}", "JDM #{std}" ] }
      plain = current.gsub(PAINT, " ").scan(REFERENCE).filter_map do |prefix, code|
        written = "#{prefix} #{code}"
        normalized = RfqStandard.normalize(written)
        [ written, normalized ] if normalized
      end
      (paint + plain).uniq(&:first)
    end

    # A Deere paint call-out: the paint standard and the colour/quality code run together ("JDM F9T" = colour F9T;
    # "JDM F11T1X" = finish paint, colour F9T, quality class 1, modified). The standard is F9 (colours), F11 (finish
    # paint) or F12 (primer); the code goes into the note (StandardRequirement.paint_note).
    PAINT = /(?<![A-Z])JDM[ \t-]*(F(?:9|11|12))([A-Z]{1,3}\d?X?)\b/
    PAINT_REFERENCE = /\AJDM (F(?:9|11|12))([A-Z]{1,3})(\d)?(X)?\z/

    # "JDM F11T1X" => ["F11", "T", "1", "X"]; anything else nil.
    def self.paint_callout(reference)
      m = reference.to_s.upcase.squish.sub(/\AJDM[\s-]*/, "JDM ").match(PAINT_REFERENCE)
      m && m.captures
    end

    def self.history?(line)
      line.match?(/\bWAS\b/) && line.match?(/\b\d{4}-\d{2}-\d{2}\b|\b\d{1,2}[A-Z]{3}\d{2,4}\b/)
    end

    STEEL_STANDARD = "JDM A0".freeze

    # "JDM 5160H" / "JDM 1080F" (a four-digit steel grade after JDM) => "5160H"; anything else nil.
    def self.steel_grade(reference)
      reference.to_s.upcase.squish[/\AJDM[\s-]*(\d{4}[A-Z]?)\z/, 1]
    end

    # The text of a picture by OCR ("" when tesseract is missing or fails). Sparse-text mode: a drawing's lettering is
    # scattered over the sheet.
    def self.ocr(path)
      out, _err, status = Open3.capture3("tesseract", path, "-", "--psm", "11")
      status.success? ? out : ""
    rescue Errno::ENOENT
      ""
    end

    def self.link!(drawing)
      return [] unless drawing.file.attached?

      type = drawing.file.content_type.to_s
      found = if type.include?("zip")
                pdfs_in_zip(drawing.file.download).flat_map { |pdf| call(pdf) }.uniq(&:last)
              elsif type.start_with?("image/")
                call(drawing.file.download, image: true)
              else
                call(drawing.file.download)
              end
      found.map do |written, code|
        # A steel grade written the JDM way ("JDM 5160H"): it is defined in JDM A0 (carbon, alloy and stainless steels),
        # not a standard of its own on JDSN.
        code = STEEL_STANDARD if steel_grade(written)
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
