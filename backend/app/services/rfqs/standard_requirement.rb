require "open3"
require "tmpdir"

module Rfqs
  # SOP Part F: turn a downloaded Deere engineering standard (PDF) into the requirement note that replaces the removed
  # reference on the drawing — the way a person would it by hand: open the standard, read the requirement, copy the text.
  #
  # Plain Ruby only (pdftotext + text handling). A Deere standard, or any of its text, must NEVER be sent to an AI/LLM or
  # any external service. The Deere standard number itself is stripped from the output (it must not appear on the drawing).
  #
  #   Rfqs::StandardRequirement.call(pdf_bytes, code: "JDS G113")  # => "requirement text…" (a few points) or "" if none
  class StandardRequirement
    # Section headings whose body is the supplier requirement, best first.
    HEADING = /\A\d*\.?\d*\s*(SCOPE|REQUIREMENTS?|GENERAL(?:\s+REQUIREMENTS?)?|MATERIAL(?:S)?|PURPOSE|APPLICATION)\b/i
    # A line that starts a new numbered/lettered section (so we stop copying the current one).
    NEXT_SECTION = /\A(\d+(\.\d+)*|[A-Z])[.)]\s+[A-Z]/
    # Front matter / boilerplate to drop.
    NOISE = /\b(JOHN DEERE|DEERE\s*&\s*COMPANY|CONFIDENTIAL|PROPRIETARY|COPYRIGHT|ALL RIGHTS RESERVED|PRINTED COPY|
             UNCONTROLLED|SUPERSEDES|EFFECTIVE\s+DATE|REVISION\s+HISTORY|TABLE\s+OF\s+CONTENTS|PAGE\s+\d+\s+OF\s+\d+)\b/ix
    # A JDSN standard number token (JDM H30, JDS-G113 …) — stripped so no Deere standard number reaches the drawing.
    STD_TOKEN = /\bJD[A-Z]{1,3}[ \t-]*[A-Z]{0,3}-?\d{1,5}[A-Z]?\b/i
    MAX_CHARS = 900
    MAX_POINTS = 5

    def self.call(pdf_data, code: nil)
      new(pdf_data, code).call
    end

    # Extract the requirement from a downloaded standard and write it onto every drawing that references it (the way a
    # person pastes it in by hand). No-op if the standard has no file or nothing extractable.
    def self.apply!(standard)
      return "" unless standard&.file&.attached?

      text = call(standard.file.download, code: standard.code)
      RfqDrawingStandard.where(rfq_standard_id: standard.id).update_all(requirement: text) if text.present?
      text
    end

    def initialize(pdf_data, code = nil)
      @pdf_data = pdf_data
      @code = code.to_s
    end

    def call
      lines = clean(read_text)
      return "" if lines.empty?

      body = section(lines) || fallback(lines)
      format(body)
    end

    private

    def read_text
      Dir.mktmpdir("standard") do |dir|
        path = File.join(dir, "standard.pdf")
        File.binwrite(path, @pdf_data)
        out, _err, status = Open3.capture3("pdftotext", "-layout", "-f", "1", "-l", "8", path, "-")
        status.success? ? out : ""
      end
    rescue StandardError
      ""
    end

    # One squished line per source line, with noise, page numbers and standard-number tokens dropped.
    def clean(text)
      text.to_s.split("\n").map do |line|
        line.gsub(STD_TOKEN, " ").gsub(/\s+/, " ").strip
      end.reject do |line|
        line.empty? || line.match?(NOISE) || line.match?(/\A[\d.\s()\-]+\z/) || line.length < 3
      end
    end

    # The body of the first requirement section (Scope/Requirements/General/Material…): the lines after its heading up to
    # the next section heading, boilerplate run, or the character cap.
    def section(lines)
      start = lines.index { |l| l.match?(HEADING) }
      return nil unless start

      collected = []
      lines[(start + 1)..].to_a.each do |line|
        break if line.match?(HEADING) || line.match?(NEXT_SECTION)

        collected << line
        break if collected.join(" ").length >= MAX_CHARS
      end
      collected = [ lines[start].sub(HEADING, "").strip ].reject(&:empty?) + collected if collected.empty?
      collected.presence
    end

    # No clear heading: the first substantial block of prose after the front matter (title, dates, codes).
    def fallback(lines)
      block = []
      lines.each do |line|
        block << line
        break if block.join(" ").length >= MAX_CHARS
      end
      block.presence
    end

    # Join, cap at a sentence boundary, split into up to five points (keeping any natural numbering/bullets).
    def format(body)
      return "" if body.blank?

      text = body.join(" ").gsub(/\s+/, " ").strip
      text = text[0, MAX_CHARS].sub(/\s+\S*\z/, "") if text.length > MAX_CHARS
      points = text.split(/(?<=[.;])\s+(?=[A-Z0-9])/).map { |s| s.strip.sub(/\A[•\-•]\s*/, "").sub(/\A\d+[.)]\s*/, "") }
                   .reject(&:blank?)
      points = [ text ] if points.empty?
      points.first(MAX_POINTS).join("\n")
    end
  end
end
