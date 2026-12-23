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
  # A quote due date is Deere's (JDSN shows a date only): the RFQ is past due once that day has ended in Deere's own time
  # (Moline, US Central), not at midnight in India, 10 to 11.5 hours earlier.
  DEERE_TIME_ZONE = "America/Chicago".freeze

  # Today at Deere: an RFQ due before this day is past due (the RFQ list's tabs, the archive, the reminders).
  def self.deere_today(now = Time.current)
    now.in_time_zone(DEERE_TIME_ZONE).to_date
  end

  belongs_to :new_in_dump, class_name: "RfqDump", optional: true
  belongs_to :due_changed_in_dump, class_name: "RfqDump", optional: true
  belongs_to :last_dump, class_name: "RfqDump", optional: true
  belongs_to :quote_submitted_by, class_name: "User", optional: true
  # Who last changed Quote submitted (to Y or N) and when; quote_submitted_undo holds the value before (#undo_state).
  belongs_to :quote_submitted_changed_by, class_name: "User", optional: true
  # Part B: the quote lines (parts) and the Quote Line Items file downloaded from the RFQ's Bulk Quote page.
  has_many :lines, class_name: "RfqLine", dependent: :destroy
  has_one_attached :line_items_file

  validates :entity, inclusion: { in: ENTITY_KEYS }
  validates :rfq_number, presence: true
  validates :part_category, length: { maximum: 100 }
  # Point 8 of the client feedback: Part Category is one of the fixed list (RfqCategory), saved with the list's own
  # spelling; a name not in the list is refused (add it to the list first). Checked only when it changes.
  before_validation(if: :will_save_change_to_part_category?) { self.part_category = RfqCategory.named(part_category)&.name || part_category.to_s.squish.presence }
  validate(if: -> { will_save_change_to_part_category? && part_category.present? }) do
    errors.add(:part_category, "is not in the list of part categories: pick one, or add it as a new category") unless RfqCategory.named(part_category)
  end

  scope :open, -> { where(open: true) }
  # Points 5 and 6 of the client feedback (22 Dec 2026): the list shows RFQs due today or later first, past-due ones in
  # their own tab, and moves an RFQ to the archive (archived_at) once its due date has passed and every part has a Quote
  # / NQ decision (Rfqs::DecisionReminderJob: after the due date, parts still without one become NQ).
  scope :archived, -> { where.not(archived_at: nil) }
  scope :not_archived, -> { where(archived_at: nil) }
  scope :current, ->(today) { not_archived.where("rfqs.due_date IS NULL OR rfqs.due_date >= ?", today) }
  scope :past_due, ->(today) { not_archived.where("rfqs.due_date < ?", today) }

  # The day the RFQ arrived: when it was first seen in a JDSN RFQ dump (created_at; the dump has no issue date). The
  # reminder counts the days waiting from it.
  def arrived_on
    created_at.to_date
  end

  def self.entity_label(entity)
    ENTITIES.dig(entity.to_s, :label) || entity.to_s
  end
end
