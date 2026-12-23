require "zip"

module Rfqs
  # The Supplier pack of one RFQ (SASH feedback 22 Dec 2026, point 3): the files a supplier may get, and nothing else.
  # One ZIP with the RFQ's sanitised drawings only, each named <SASH PN>_<rev>.pdf at its top level: never a Deere
  # original, a JD standard, the Quote Line Items, the working sheet, the RFQ number or a note naming a Deere part. The
  # full RFQ pack (Rfqs::Pack) stays internal.
  #
  # Made only when every part of the RFQ has a usable SASH PN (SashPartNumber: not missing, not a Deere number) and each
  # sanitised drawing carries the part's current SASH PN in its name, without the Deere number (#problems). A drawing not
  # sanitised (yet, or not clean) is left out (#left_out).
  #
  # Reads only: the caller refreshes the SASH PNs first (Rfqs::SashNumbers).
  #
  #   pack = Rfqs::SupplierPack.new(rfq)
  #   pack.problems   # => [] or ["Quote 4673947 (JXRE321692): JXRE321692 is the Deere part number itself.", …]
  #   pack.tempfile   # => Tempfile holding the ZIP (rewound; the caller closes and unlinks it); Blocked when #problems
  class SupplierPack
    class Blocked < StandardError
      attr_reader :problems

      def initialize(problems)
        @problems = problems
        super("Supplier pack not made: #{problems.join(' ')}")
      end
    end

    SANITISED = %w[ready approved].freeze

    # line_ids: only these parts (Send to suppliers, point 11: the parts going to one supplier); nil = every listed part.
    def initialize(rfq, line_ids: nil)
      @rfq = rfq
      @line_ids = line_ids
    end

    def filename
      "Supplier pack #{Time.current.to_date.iso8601}.zip"
    end

    # Why the pack cannot be made (internal: names the Deere part), empty when it can.
    def problems
      @problems ||= begin
        list = lines.filter_map do |line|
          why = SashPartNumber.problem(line.sash_pn, line.part_number)
          "#{label(line)}: #{why}." if why
        end
        list += files.filter_map { |line, drawing, _name| stale(line, drawing) }
        list << "No part has a sanitised drawing yet." if list.empty? && files.empty?
        list
      end
    end

    # [line, drawing, name in the ZIP] of every sanitised drawing, in quote order.
    def files
      @files ||= begin
        used = Set.new
        lines.flat_map do |line|
          line.drawings.sort_by(&:id).select { |d| sanitised?(d) }.map do |drawing|
            base = [ line.sash_pn, line.revision.to_s.strip.presence ].compact.join("_")
            name, n = "#{base}.pdf", 1
            name = "#{base} (#{n += 1}).pdf" until used.add?(name.downcase)
            [ line, drawing, name ]
          end
        end
      end
    end

    # Drawings of the RFQ's parts not in the pack (not sanitised yet, or not clean).
    def left_out
      lines.sum { |line| line.drawings.count { |d| !sanitised?(d) } }
    end

    def tempfile
      raise Blocked, problems if problems.any?

      file = Tempfile.new([ "supplier-pack", ".zip" ], binmode: true)
      file.close
      Zip::OutputStream.open(file.path) do |zip|
        files.each do |_line, drawing, name|
          data = drawing.sanitised_file.download
          zip.put_next_entry(name)
          zip.write(data)
        end
      end
      file.open
      file
    rescue StandardError
      file&.close!
      raise
    end

    private

    def lines
      @lines ||= begin
        scope = @rfq.lines.listed
        scope = scope.where(id: @line_ids) if @line_ids
        scope.order(:quote_number).includes(drawings: { sanitised_file_attachment: :blob }).to_a
      end
    end

    def sanitised?(drawing)
      SANITISED.include?(drawing.sanitise_status) && drawing.sanitised_file.attached?
    end

    def label(line)
      "Quote #{line.quote_number} (#{line.part_number})"
    end

    # A sanitised drawing made under another SASH PN (its title block carries that one), or whose name holds the Deere
    # number: it must be sanitised again first.
    def stale(line, drawing)
      name = SashPartNumber.bare(drawing.sanitised_filename)
      core = SashPartNumber.bare(line.part_number).delete_prefix("JX")
      if core.length >= 4 && name.include?(core)
        "#{label(line)}: the sanitised drawing's name carries the Deere number: sanitise it again."
      elsif !name.start_with?(SashPartNumber.bare(line.sash_pn))
        "#{label(line)}: the drawing was sanitised under another SASH PN (#{drawing.sanitised_filename}): sanitise it again."
      end
    end
  end
end
