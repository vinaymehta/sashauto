module Rfqs
  # The other RFQs the same Deere part is on (client feedback 24 Dec 2026, point 6): Deere asks for a part again in a
  # new RFQ, or in two RFQs at once, so the working sheet and the RFQ's parts show "Also in RFQ 714026 (Archived)" with
  # a link to it. The same part = the same Deere PN letters and digits (SashPartNumber.bare), as Rfqs::LastQuotes. Every
  # other RFQ counts, in whichever tab of the RFQ list it is (Open, Past due, Archived: Api::RfqsController#in_view),
  # closed in JDSN or not; a part no longer listed on an RFQ does not. One query for all the lines.
  #
  #   Rfqs::OtherRfqs.call(lines)   # => { line id => [{ id:, rfq_number:, entity:, tab:, due_date:, open:, eau: }] }
  module OtherRfqs
    module_function

    def call(lines, today: Rfq.deere_today)
      by_bare = lines.group_by { |l| SashPartNumber.bare(l.part_number) }.except("")
      return {} if by_bare.empty?

      found = RfqLine.listed.joins(:rfq).where("#{SashNumbers.bare_sql('rfq_lines.part_number')} IN (?)", by_bare.keys)
                     .pluck(Arel.sql(SashNumbers.bare_sql("rfq_lines.part_number")), :rfq_id, "rfqs.rfq_number", "rfqs.entity",
                            "rfqs.due_date", "rfqs.archived_at", "rfqs.open", "rfq_lines.eau")
                     .group_by(&:first)
      by_bare.each_with_object({}) do |(bare, own), result|
        own.each do |line|
          rows = Array(found[bare]).reject { |row| row[1] == line.rfq_id }
          others = rows.uniq { |row| row[1] }
          # The latest due date first: the RFQ most likely to matter now.
          result[line.id] = others.sort_by { |row| [ row[4] ? 0 : 1, -(row[4]&.jd || 0) ] }.map do |_, id, number, entity, due, archived_at, open|
            { id: id, rfq_number: number, entity: entity, tab: tab(due, archived_at, today), due_date: due, open: open,
              eau: eau(rows.select { |row| row[1] == id }) }
          end
        end
      end
    end

    # The part's EAU on that RFQ (client feedback 25 Dec 2026, point 10: the real volume Deere asks for, to bargain with
    # the supplier): the sum when the part is on two of its quote lines; nil when JDSN gave none.
    def eau(rows)
      values = rows.filter_map(&:last)
      values.any? ? Serializers.qty(values.sum) : nil
    end

    # The RFQ list's tab (Rfq scopes current / past_due / archived).
    def tab(due_date, archived_at, today)
      return "archived" if archived_at

      due_date && due_date < today ? "past_due" : "current"
    end
  end
end
