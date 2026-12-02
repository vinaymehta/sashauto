# An open (or no longer listed) John Deere RFQ of one SASH entity, as JDSN lists it in the RFQ dump (Quote Search →
# By RFQ → Table Options → Excel Download), with the tracker columns SASH keeps (SOP Part C): Part Category and Quote
# Submitted. Each dump of the entity updates it (Rfqs::DumpImport): an RFQ first seen (or back) in a dump is "new" in
# that dump, a changed Quote Due Date keeps the previous date, and an RFQ the latest dump no longer lists is closed.
# Its quote lines and drawings come from the RFQ itself in JDSN (Rfqs::DetailsImport); details_synced_at says when.
class Rfq < ApplicationRecord
  # The two SASH entities Deere sends RFQs to: the Supplier code JDSN's Supplier dropdown shows for each.
  ENTITIES = {
    "india" => { code: "0000372699", label: "SASH India", name: "SASH AUTOTECH PVT LIMITED" },
    "inc" => { code: "0000383803", label: "SASH Autotech Inc (US)", name: "SASH Autotech, Inc." }
  }.freeze
  ENTITY_KEYS = ENTITIES.keys.freeze

  belongs_to :new_in_dump, class_name: "RfqDump", optional: true
  belongs_to :due_changed_in_dump, class_name: "RfqDump", optional: true
  belongs_to :last_dump, class_name: "RfqDump", optional: true
  belongs_to :quote_submitted_by, class_name: "User", optional: true
  # Part B: the quote lines (parts) and the Quote Line Items file downloaded from the RFQ's Bulk Quote page.
  has_many :lines, class_name: "RfqLine", dependent: :destroy
  has_one_attached :line_items_file

  validates :entity, inclusion: { in: ENTITY_KEYS }
  validates :rfq_number, presence: true
  validates :part_category, length: { maximum: 100 }

  scope :open, -> { where(open: true) }

  def self.entity_label(entity)
    ENTITIES.dig(entity.to_s, :label) || entity.to_s
  end
end
