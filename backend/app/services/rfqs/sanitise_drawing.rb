require "open3"
require "tmpdir"

module Rfqs
  # SOP Part F for one RFQ drawing: links the Deere standards it references, fills their requirement notes from the
  # downloaded standards, sanitises it (Rfqs::DrawingSanitiser) and keeps the cleaned copy apart from the original
  # (RfqDrawing#sanitised_file). Then runs the SOP's handover checks ("Check every drawing before handover") on the
  # result itself:
  #
  # * text search finds none of DEERE, JOHN, JX, JD, the Deere PN (or its digits), CONFIDENTIAL, PROPRIETARY, COPYRIGHT;
  # * the PDF metadata is empty;
  # * the SASH PN is on the drawing and the file name is <SASH PN>_<rev>.pdf;
  # * the sanitiser had no warning (Deere PN not found, no title block …).
  #
  # The text search runs on the cleaned drawing's text AND on its picture by OCR (the cleaned page is an image: lettering
  # left on it is not text). There is no approval step (SASH dropped it), so these checks are the gate: a drawing that
  # fails any of them, or that the sanitiser could not fully clean (no title block found, Deere PN not found …), gets no
  # sanitised copy and stays "none" with its warnings (raises NotClean); only a clean one becomes "ready" for the pack.
  #
  #   Rfqs::SanitiseDrawing.call(drawing, by: user)   # => drawing ("ready") | raises NotClean / Error
  class SanitiseDrawing
    class Error < StandardError; end
    class NotClean < Error; end

    # Sanitiser warnings that mean Deere data may be left on the drawing.
    BLOCKING = /\ACheck failed|No title block was found|was not found on the drawing|no text layer|were left off|Scanned drawing/

    FORBIDDEN = %w[DEERE JOHN CONFIDENTIAL PROPRIETARY COPYRIGHT].freeze

    def self.call(...)
      new(...).call
    end

    def initialize(drawing, by:)
      @drawing = drawing
      @by = by
    end

    def call
      raise Error, "The drawing file is missing." unless @drawing.file.attached?
      raise Error, "Only a PDF drawing can be sanitised (this one is #{@drawing.file.content_type})." unless pdf?

      line = @drawing.rfq_line
      raise Error, "Give this part a SASH PN first, then sanitise." if line.sash_pn.blank?

      data = @drawing.file.download

      StandardReferences.link!(@drawing)
      @drawing.drawing_standards.includes(:rfq_standard).each do |ds|
        StandardRequirement.apply!(ds.rfq_standard) if ds.requirement.blank? && ds.rfq_standard&.file&.attached?
      end
      # A drawing-practice standard (JDS-G113, the title block) only comes off: no note goes back for it.
      requirements = @drawing.drawing_standards.reload.includes(:rfq_standard).reject { |ds| ds.rfq_standard&.drawing_practice? }
                             .map { |ds| { ref: ds.reference, text: ds.requirement } }

      result = sanitise_sheets(data, line, requirements)
      warnings = result.report[:warnings] + failed_checks(result, line)
      blocking = warnings.select { |w| w.sub(/\ASheet \d+: /, "").match?(BLOCKING) }
      if blocking.any?
        @drawing.sanitised_file.purge if @drawing.sanitised_file.attached?
        @drawing.update!(sanitise_status: "none", sanitise_warnings: warnings, sanitised_filename: nil, sanitised_at: nil)
        raise NotClean, "Not clean, so not ready: #{blocking.join(' ')}"
      end
      @drawing.sanitised_file.attach(io: StringIO.new(result.pdf), filename: result.filename, content_type: "application/pdf")
      @drawing.update!(sanitise_status: "ready", sanitise_warnings: warnings, sanitised_filename: result.filename,
                       sanitised_at: Time.current, sanitised_by: @by)
      @drawing
    rescue DrawingSanitiser::Error => e
      raise Error, e.message
    end

    private

    # DrawingSanitiser cleans one sheet. A drawing of several sheets (612649's 018307.pdf: sheet 2 holds the heat
    # treatment and its own title block) is split, each sheet cleaned on its own (the requirement notes go on sheet 1
    # only), and the cleaned sheets joined again: no sheet is lost, every title block is blanked.
    def sanitise_sheets(data, line, requirements)
      args = { deere_pn: line.part_number, sash_pn: line.sash_pn, revision: line.revision }
      Dir.mktmpdir("sheets") do |dir|
        source = File.join(dir, "drawing.pdf")
        File.binwrite(source, data)
        pages = Open3.capture3("pdfinfo", source).first[/^Pages:\s+(\d+)/, 1].to_i
        return DrawingSanitiser.call(data, **args, requirements: requirements) if pages <= 1

        run("pdfseparate", source, File.join(dir, "sheet-%d.pdf"))
        results = (1..pages).map do |n|
          DrawingSanitiser.call(File.binread(File.join(dir, "sheet-#{n}.pdf")), **args, requirements: n == 1 ? requirements : [])
        end
        parts = results.each_with_index.map { |r, i| File.join(dir, "clean-#{i + 1}.pdf").tap { |f| File.binwrite(f, r.pdf) } }
        joined = File.join(dir, "joined.pdf")
        run("pdfunite", *parts, joined)
        warnings = results.each_with_index.flat_map { |r, i| r.report[:warnings].map { |w| "Sheet #{i + 1}: #{w}" } }
        DrawingSanitiser::Result.new(pdf: File.binread(joined), filename: results.first.filename,
                                     report: results.first.report.merge(warnings: warnings), preview_png: nil)
      end
    end

    def run(*command)
      _out, err, status = Open3.capture3(*command)
      raise Error, "#{command.first} failed: #{err.lines.first&.strip}" unless status.success?
    end

    def pdf?
      @drawing.file.content_type.to_s.include?("pdf") || @drawing.filename.to_s.downcase.end_with?(".pdf")
    end

    # The SOP's checks on the sanitised PDF: each failure as a warning line.
    def failed_checks(result, line)
      text, seen, info = Dir.mktmpdir("check") do |dir|
        path = File.join(dir, "sanitised.pdf")
        File.binwrite(path, result.pdf)
        Open3.capture3("pdftoppm", "-r", "300", "-gray", "-png", path, File.join(dir, "page"))
        ocr = Dir[File.join(dir, "page*.png")].sort.map { |png| Open3.capture3("tesseract", png, "-", "--psm", "11").first }.join("\n")
        [ Open3.capture3("pdftotext", "-layout", path, "-").first, ocr, Open3.capture3("pdfinfo", path).first ]
      end
      up = text.upcase
      # What a person would see on the picture (OCR): the words only, as OCR also reads line art as stray letters.
      seen_up = seen.upcase
      seen_hits = (FORBIDDEN + %w[MOLINE]).select { |w| seen_up.match?(/\b#{w}\b/) } # Moline, Illinois: Deere's address
      seen_hits << "a Deere standard (JDM/JDS …)" if seen_up.match?(/\bJD[MSHQN]\s*-?\s*[A-Z]?\d/)
      hits = FORBIDDEN.select { |w| up.include?(w) }
      hits << "JX" if up.match?(/\bJX/)
      hits << "JD" if up.match?(/\bJD/)
      pn = line.part_number.to_s.upcase.gsub(/[^A-Z0-9]/, "")
      digits = pn.gsub(/\D/, "")
      hits << "the Deere PN" if pn.present? && up.gsub(/[^A-Z0-9]/, "").include?(pn)
      hits << "the Deere PN digits" if digits.size >= 5 && up.scan(/\d+/).any? { |n| n.include?(digits) }
      meta = info.lines.grep(/\A(?:Title|Author|Subject|Keywords|Creator|Producer):\s*\S/).map { |l| l.split(":").first }

      failed = []
      failed << "Check failed: the cleaned drawing still has #{hits.join(', ')} in its text." if hits.any?
      pn_seen = pn.length >= 5 && seen_up.gsub(/[^A-Z0-9]/, "").include?(pn)
      seen_hits << "the Deere PN" if pn_seen
      failed << "Check failed: #{seen_hits.join(', ')} can still be read on the cleaned drawing (OCR)." if seen_hits.any?
      failed << "Check failed: the cleaned PDF has metadata (#{meta.join(', ')})." if meta.any?
      failed << "Check failed: the SASH PN is not on the cleaned drawing." unless up.include?(line.sash_pn.to_s.upcase)
      unless result.filename.start_with?(line.sash_pn.to_s) && !result.filename.upcase.include?(pn)
        failed << "Check failed: the file name is not <SASH PN>_<rev>.pdf."
      end
      failed
    end
  end
end
