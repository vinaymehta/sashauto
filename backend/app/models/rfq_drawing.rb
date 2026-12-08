# A Deere drawing of a quote line, downloaded from the quote line pop-up's Attached Files in JDSN (SOP "01 Deere
# Original"): internal only, reached only by RFQ users through Api::RfqsController#drawing. `sanitised_file` is the cleaned
# copy (SOP Part F, "03 Sanitised"): made by Rfqs::DrawingSanitiser, goes into the RFQ pack as soon as it is made; a supplier
# gets it (sanitise_status none -> ready; "approved" / "rejected" only on old rows).
class RfqDrawing < ApplicationRecord
  SANITISE_STATUSES = %w[none ready approved rejected].freeze

  belongs_to :rfq_line
  belongs_to :sanitised_by, class_name: "User", optional: true
  has_many :drawing_standards, class_name: "RfqDrawingStandard", dependent: :destroy
  has_many :standards, through: :drawing_standards, source: :rfq_standard
  has_one_attached :file
  has_one_attached :sanitised_file

  validates :sanitise_status, inclusion: { in: SANITISE_STATUSES }
end
