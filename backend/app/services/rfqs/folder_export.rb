require "zip"

module Rfqs
  # The SOP's whole RFQ folder tree (Part C) as one ZIP, for RFQ users only (internal: Deere originals and standards).
  # Deere's data sits under INTERNAL folders (SASH feedback 22 Dec 2026, point 3):
  #
  #   RFQs/
  #     INTERNAL/
  #       JDSN RFQ Master Working.xlsx                  Rfqs::MasterWorkingExport: every open RFQ of both entities
  #       JDSN RFQ Dump - SASH India - YYYY-MM-DD.xlsx  the latest stored dump of each entity (the day it was read;
  #       JDSN RFQ Dump - SASH Inc - YYYY-MM-DD.xlsx    its own extension kept)
  #     John Deere (JDSN)/
  #       RFQ <n>/ …                                    Rfqs::Pack, one folder per RFQ given
  #     INTERNAL/README.txt                             only when something was left out: what and why, per RFQ by
  #                                                     position (it names JD standards: internal)
  #
  # The RFQ folders are only those of the RFQs given (one for the per-RFQ download); the Master Working always lists
  # every open RFQ. Two RFQ folders of the same name get " (2)" …
  #
  # Written straight to a file (rubyzip on disk), one stored file in memory at a time. Reads only: the caller refreshes
  # the SASH PNs first (Rfqs::SashNumbers) when it wants them current.
  #
  #   Rfqs::FolderExport.new(rfqs).write(path)
  #   Rfqs::FolderExport.tempfile(rfqs)   # => Tempfile holding the ZIP (rewound; the caller closes and unlinks it)
  class FolderExport
    ROOT = "RFQs".freeze
    INTERNAL = "#{ROOT}/#{Pack::INTERNAL}".freeze
    JDSN = "John Deere (JDSN)".freeze
    DUMP_NAMES = { "india" => "SASH India", "inc" => "SASH Inc" }.freeze

    def self.tempfile(rfqs)
      file = Tempfile.new([ "rfqs-folder", ".zip" ], binmode: true)
      file.close
      new(rfqs).write(file.path)
      file.open
      file
    rescue StandardError
      file&.close!
      raise
    end

    def initialize(rfqs)
      order = Rfq::ENTITY_KEYS
      @rfqs = rfqs.to_a.sort_by { |r| [ order.index(r.entity) || order.size, r.due_date ? 0 : 1, r.due_date || Date.new, r.rfq_number.to_s ] }
    end

    # Writes the ZIP to path; returns the notes (what was left out), as in README.txt.
    def write(path)
      @notes = []
      Zip::OutputStream.open(path) do |zip|
        zip.put_next_entry("#{ROOT}/")
        zip.put_next_entry("#{INTERNAL}/")
        zip.put_next_entry("#{ROOT}/#{JDSN}/")
        add_master(zip)
        add_dumps(zip)
        add_rfqs(zip)
        add_readme(zip) if @notes.any?
      end
      @notes
    end

    private

    def add_master(zip)
      zip.put_next_entry("#{INTERNAL}/#{MasterWorkingExport::FILENAME}")
      zip.write(MasterWorkingExport.call(Rfq.open, latest_ids: latest.values.map(&:id)))
    end

    def add_dumps(zip)
      Rfq::ENTITY_KEYS.each do |entity|
        label = "JDSN RFQ Dump - #{DUMP_NAMES[entity]}"
        dump = latest[entity]
        next note(nil, "#{label}: no RFQ dump of #{DUMP_NAMES[entity]} stored yet.") unless dump
        next note(nil, "#{label}: the latest dump's file is not stored.") unless dump.file.attached?

        begin
          data = dump.file.download
        rescue ActiveStorage::FileNotFoundError
          next note(nil, "#{label}: the latest dump's file is missing from storage.")
        end
        ext = File.extname(dump.file.filename.to_s).presence || ".xlsx"
        zip.put_next_entry("#{INTERNAL}/#{label} - #{dump.created_at.to_date.iso8601}#{ext}")
        zip.write(data)
      end
    end

    def add_rfqs(zip)
      used = Set.new
      @rfqs.each do |rfq|
        name = Pack.root_name(rfq)
        folder, n = name, 1
        folder = "#{name} (#{n += 1})" until used.add?(folder.downcase)
        Pack.new(rfq).write_into(zip, prefix: "#{ROOT}/#{JDSN}", folder: folder).each { |text| note("#{folder} (#{Rfq.entity_label(rfq.entity)})", text) }
      end
    end

    def note(section, text)
      @notes << [ section, text ]
    end

    def add_readme(zip)
      sections = @notes.group_by(&:first).map do |section, notes|
        "#{section || ROOT}:\n#{notes.map { |(_, text)| "- #{text}" }.join("\n")}"
      end
      zip.put_next_entry("#{INTERNAL}/README.txt")
      zip.write("Left out of this download:\n\n#{sections.join("\n\n")}\n")
    end

    def latest
      @latest ||= RfqDump.latest_by_entity
    end
  end
end
