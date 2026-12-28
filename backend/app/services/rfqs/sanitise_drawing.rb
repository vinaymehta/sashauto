require "open3"
require "tmpdir"

module Rfqs
  # SOP Part F for one RFQ drawing: links the Deere standards it references, fills their requirement notes from the
  # downloaded standards, sanitises it (Rfqs::DrawingSanitiser) and keeps the cleaned copy apart from the original
  # (RfqDrawing#sanitised_file). Then runs the SOP's handover checks ("Check every drawing before handover") on the
  # result itself:
  #
  # * text search finds none of DEERE, JOHN, JX, JD, the Deere PN (or its digits), CONFIDENTIAL, PROPRIETARY, COPYRIGHT;
  # * no Deere-shaped part number (a child part's: E73747, H125892) is left, other than the SASH PNs written on it;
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
    # ("were left off" is not here: a requirement point that named Deere is dropped, which is the safe outcome. A note
    # missing altogether holds the drawing back before it is cleaned: #hold_for_missing_notes.)
    BLOCKING = /\ACheck failed|No title block was found|was not found on the drawing|no text layer|Scanned drawing/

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
      if (deere = SashPartNumber.problem(line.sash_pn, line.part_number))
        raise Error, "The SASH PN cannot go on a drawing: #{deere}. Correct it first, then sanitise."
      end

      data = @drawing.file.download

      StandardReferences.link!(@drawing)
      @drawing.drawing_standards.includes(:rfq_standard).each do |ds|
        StandardRequirement.apply!(ds.rfq_standard) if ds.requirement.blank? && ds.rfq_standard&.file&.attached?
      end
      # A drawing-practice standard (JDS-G113, the title block) only comes off: no note goes back for it.
      standards = @drawing.drawing_standards.reload.includes(:rfq_standard).reject { |ds| ds.rfq_standard&.drawing_practice? }
      hold_for_missing_notes(standards)
      requirements = standards.map { |ds| { ref: ds.reference, text: ds.requirement, title: ds.rfq_standard&.description } }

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

    # SOP Part F: a Deere standard reference comes off the drawing and its requirement goes on as a note. A reference
    # whose note is not there yet (the standard not downloaded, withdrawn, not on JDSN, or nothing to copy from it) would
    # leave the supplier without the requirement: the drawing is held back ("none", with why) until the note is there,
    # by the standards download or typed with Edit note (a note a person cleared on purpose counts as given).
    def hold_for_missing_notes(standards)
      missing = standards.select { |ds| ds.requirement.blank? && !ds.requirement_manual }
      return if missing.empty?

      why = missing.map do |ds|
        state = ds.rfq_standard ? ds.rfq_standard.status.tr("_", " ") : "unknown"
        "#{ds.reference} (#{state == 'active' ? 'downloaded, nothing to copy' : state})"
      end
      # The note comes only from the Deere standard itself: the standards download runs after each Sync from JDSN and
      # sanitises the drawing again by itself (RfqStandardsJob, RfqPrepareJob).
      warning = "Waiting for the Deere standard #{why.join(', ')}: it is downloaded at the next Sync from JDSN, and this drawing is sanitised again then."
      @drawing.sanitised_file.purge if @drawing.sanitised_file.attached?
      @drawing.update!(sanitise_status: "none", sanitise_warnings: [ warning ], sanitised_filename: nil, sanitised_at: nil)
      raise NotClean, warning
    end

    # DrawingSanitiser cleans one sheet. A drawing of several sheets (612649's 018307.pdf: sheet 2 holds the heat
    # treatment and its own title block) is split, each sheet cleaned on its own (the requirement notes go on sheet 1
    # only), and the cleaned sheets joined again: no sheet is lost, every title block is blanked.
    def sanitise_sheets(data, line, requirements)
      args = { deere_pn: line.part_number, sash_pn: line.sash_pn, revision: line.revision, commodity_letter: line.commodity_letter,
               part_name: line.description.presence || line.shop_description }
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
        children = results.map { |r| r.report[:child_numbers].to_h }.reduce({}, :merge)
        DrawingSanitiser::Result.new(pdf: File.binread(joined), filename: results.first.filename,
                                     report: results.first.report.merge(warnings: warnings, child_numbers: children), preview_png: nil)
      end
    end

    def run(*command)
      _out, err, status = Open3.capture3(*command)
      raise Error, "#{command.first} failed: #{err.lines.first&.strip}" unless status.success?
    end

    def pdf?
      @drawing.file.content_type.to_s.include?("pdf") || @drawing.filename.to_s.downcase.end_with?(".pdf")
    end

    OCR_DPI = 300
    OCR_TILE = 12_000 # pixels: a larger page (a 136 in long sheet: about 41,000 px at 300 dpi) is read in tiles
    OCR_OVERLAP = 300 # pixels shared by neighbouring tiles, so a word on a tile edge is read whole in one of them

    # What OCR reads on every page of the PDF at OCR_DPI. A page too big for one image is read tile by tile at the same
    # resolution, so the check is as strict on a huge sheet as on a small one.
    def ocr_text(path, dir)
      info = Open3.capture3("pdfinfo", "-f", "1", "-l", "9999", path).first
      sizes = info.scan(/^Page\s+(\d+) size:\s+([\d.]+) x ([\d.]+)/)
      # No page sizes read: the whole PDF at OCR_DPI, as before (never an empty, so passing, check).
      if sizes.empty?
        Open3.capture3("pdftoppm", "-r", OCR_DPI.to_s, "-gray", "-png", path, File.join(dir, "page"))
        return Dir[File.join(dir, "page*.png")].sort.map { |png| Open3.capture3("tesseract", png, "-", "--psm", "11").first }.join("\n")
      end
      sizes.flat_map do |page, w, h|
        width = (w.to_f / 72 * OCR_DPI).ceil
        height = (h.to_f / 72 * OCR_DPI).ceil
        (0...height).step(OCR_TILE).flat_map do |y|
          (0...width).step(OCR_TILE).map do |x|
            base = File.join(dir, "p#{page}-#{x}-#{y}")
            Open3.capture3("pdftoppm", "-f", page, "-l", page, "-r", OCR_DPI.to_s, "-x", x.to_s, "-y", y.to_s,
                           "-W", [ OCR_TILE + OCR_OVERLAP, width - x ].min.to_s, "-H", [ OCR_TILE + OCR_OVERLAP, height - y ].min.to_s,
                           "-gray", "-png", "-singlefile", path, base)
            text = File.exist?("#{base}.png") ? Open3.capture3("tesseract", "#{base}.png", "-", "--psm", "11").first : ""
            FileUtils.rm_f("#{base}.png")
            text
          end
        end
      end.join("\n")
    end

    # Deere-shaped part numbers (a child part's, SASH feedback 25 Dec 2026, point 9: "E73747", "57x H125892") still on the
    # cleaned drawing, in its text or in what OCR reads. The SASH PNs written on it look the same (EK74737), so those are
    # left out, also as OCR misreads them (one letter off, I for 1 …).
    def child_numbers_left(text, seen, result, line)
      fold = ->(t) { t.tr("ILOSZBQD", "11052800") }
      ours = ([ line.sash_pn ] + result.report[:child_numbers].to_h.values).compact.map { |n| fold.(SashPartNumber.bare(n)) }
      ours_hit = lambda do |n|
        f = fold.(n)
        ours.any? { |o| f.include?(o) || o.include?(f) || ((f.length - o.length).abs <= 1 && distance(f, o) <= 1) }
      end
      words = text.split + [ "" ] + seen.split
      words.each_with_index.filter_map { |word, i| DrawingSanitiser.child_number(word, i.positive? ? words[i - 1] : nil)&.last }
           .uniq.reject { |n| ours_hit.(n) }
    end

    def distance(a, b)
      prev = (0..b.length).to_a
      a.each_char.with_index(1) do |ca, i|
        cur = [ i ]
        b.each_char.with_index(1) { |cb, j| cur << [ prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca == cb ? 0 : 1) ].min }
        prev = cur
      end
      prev.last
    end

    # The SOP's checks on the sanitised PDF: each failure as a warning line.
    def failed_checks(result, line)
      text, seen, info = Dir.mktmpdir("check") do |dir|
        path = File.join(dir, "sanitised.pdf")
        File.binwrite(path, result.pdf)
        ocr = ocr_text(path, dir)
        [ Open3.capture3("pdftotext", "-layout", path, "-").first, ocr, Open3.capture3("pdfinfo", path).first ]
      end
      up = text.upcase
      # What a person would see on the picture (OCR): the words only, as OCR also reads line art as stray letters.
      seen_up = seen.upcase
      seen_hits = (FORBIDDEN + %w[MOLINE]).select { |w| seen_up.match?(/\b#{w}\b/) } # Moline, Illinois: Deere's address
      # Any Deere code family (JDM, JDS, JDV, JDHZ …), not only the common ones: "JDV 21" got past the narrower pattern.
      # On a scan OCR glues a stray mark to the code ("UJDS 19", RFQ 622953) or reads JD as JO / ID ("JON 200"): JD is
      # looked for anywhere in a word, its misreads at a word's start.
      seen_hits << "a Deere standard (JDM/JDS …)" if seen_up.match?(/JD[A-Z]{0,3}\s*-?\s*[A-Z]?\d/) ||
                                                    seen_up.match?(/\b(?:J[O0]|ID)[MSNHQT]\s*-?\s*[A-Z]?\d/)
      hits = FORBIDDEN.select { |w| up.include?(w) }
      hits << "JX" if up.match?(/\bJX/)
      hits << "JD" if up.match?(/\bJD/)
      pn = line.part_number.to_s.upcase.gsub(/[^A-Z0-9]/, "")
      digits = pn.gsub(/\D/, "")
      hits << "the Deere PN" if pn.present? && up.gsub(/[^A-Z0-9]/, "").include?(pn)
      # The SASH PN's own text is left out first: its digits are the Deere PN's reversed, the same when they read the same
      # both ways (JXL62426 -> LE62426, RFQ 714488).
      without_sash = up.gsub(line.sash_pn.to_s.upcase, " ")
      hits << "the Deere PN digits" if digits.size >= 5 && without_sash.scan(/\d+/).any? { |n| n.include?(digits) }
      meta = info.lines.grep(/\A(?:Title|Author|Subject|Keywords|Creator|Producer):\s*\S/).map { |l| l.split(":").first }

      failed = []
      failed << "Check failed: the cleaned drawing still has #{hits.join(', ')} in its text." if hits.any?
      # OCR reads 1 as I or L, 0 as O … on a scan ("R85I69"): compared with those folded together.
      fold = ->(t) { t.gsub(/[^A-Z0-9]/, "").tr("ILOSZBQD", "11052800") }
      core = pn.delete_prefix("JX")
      pn_seen = pn.length >= 5 && (seen_up.gsub(/[^A-Z0-9]/, "").include?(pn) ||
                                   (core.length >= 5 && seen_up.split.any? { |w| fold.(w).include?(fold.(core)) }))
      seen_hits << "the Deere PN" if pn_seen
      failed << "Check failed: #{seen_hits.join(', ')} can still be read on the cleaned drawing (OCR)." if seen_hits.any?
      left = child_numbers_left(text, seen, result, line)
      failed << "Check failed: Deere part number(s) #{left.join(', ')} can still be read on the cleaned drawing." if left.any?
      # The drawing's own number, when it was not the line's (Rfqs::DrawingSanitiser#use_drawing_part_number): it must be
      # gone too, from the text and from what OCR reads.
      if (own = result.report[:warnings].join(" ")[/shows Deere part number ([A-Z0-9]+)/, 1])
        own_digits = own.gsub(/\D/, "")
        left = up.gsub(/[^A-Z0-9]/, "").include?(own) || seen_up.gsub(/[^A-Z0-9]/, "").include?(own) ||
               (own_digits.size >= 5 && (up + " " + seen_up).scan(/\d+/).any? { |n| n.include?(own_digits) })
        failed << "Check failed: the drawing's own part number #{own} can still be read on the cleaned drawing." if left
      end
      failed << "Check failed: the cleaned PDF has metadata (#{meta.join(', ')})." if meta.any?
      failed << "Check failed: the SASH PN is not on the cleaned drawing." unless up.include?(line.sash_pn.to_s.upcase)
      unless result.filename.start_with?(line.sash_pn.to_s) && !result.filename.upcase.include?(pn)
        failed << "Check failed: the file name is not <SASH PN>_<rev>.pdf."
      end
      failed
    end
  end
end
