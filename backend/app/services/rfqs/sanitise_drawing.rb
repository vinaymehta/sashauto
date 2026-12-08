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
  # * the sanitiser had no warning (Deere PN not found, no title block, a requirement note missing …).
  #
  # A failed check is added to the drawing's warnings. The result is always "ready" ("Needs check"): the SOP's visual check
  # (150-200 % zoom, side by side with the original) is a person's, who then approves it for the RFQ pack.
  #
  #   Rfqs::SanitiseDrawing.call(drawing, by: user)   # => drawing ("ready")
  class SanitiseDrawing
    class Error < StandardError; end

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
      raise Error, "Give this part a SASH PN first (Part E), then sanitise." if line.sash_pn.blank?

      StandardReferences.link!(@drawing)
      @drawing.drawing_standards.includes(:rfq_standard).each do |ds|
        StandardRequirement.apply!(ds.rfq_standard) if ds.requirement.blank? && ds.rfq_standard&.file&.attached?
      end
      # A drawing-practice standard (JDS-G113, the title block) only comes off: no note goes back for it.
      requirements = @drawing.drawing_standards.reload.includes(:rfq_standard).reject { |ds| ds.rfq_standard&.drawing_practice? }
                             .map { |ds| { ref: ds.reference, text: ds.requirement } }

      result = DrawingSanitiser.call(@drawing.file.download, deere_pn: line.part_number, sash_pn: line.sash_pn,
                                                             revision: line.revision, requirements: requirements)
      warnings = result.report[:warnings] + failed_checks(result, line)
      @drawing.sanitised_file.attach(io: StringIO.new(result.pdf), filename: result.filename, content_type: "application/pdf")
      @drawing.update!(sanitise_status: "ready", sanitise_warnings: warnings, sanitised_filename: result.filename,
                       sanitised_at: Time.current, sanitised_by: @by)
      @drawing
    rescue DrawingSanitiser::Error => e
      raise Error, e.message
    end

    private

    def pdf?
      @drawing.file.content_type.to_s.include?("pdf") || @drawing.filename.to_s.downcase.end_with?(".pdf")
    end

    # The SOP's checks on the sanitised PDF: each failure as a warning line.
    def failed_checks(result, line)
      text, info = Dir.mktmpdir("check") do |dir|
        path = File.join(dir, "sanitised.pdf")
        File.binwrite(path, result.pdf)
        [ Open3.capture3("pdftotext", "-layout", path, "-").first, Open3.capture3("pdfinfo", path).first ]
      end
      up = text.upcase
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
      failed << "Check failed: the cleaned PDF has metadata (#{meta.join(', ')})." if meta.any?
      failed << "Check failed: the SASH PN is not on the cleaned drawing." unless up.include?(line.sash_pn.to_s.upcase)
      unless result.filename.start_with?(line.sash_pn.to_s) && !result.filename.upcase.include?(pn)
        failed << "Check failed: the file name is not <SASH PN>_<rev>.pdf."
      end
      failed
    end
  end
end
