# A Deere standard referenced by RFQ drawings (SOP Part F), downloaded from JDSN's Engineering Standards page into the
# SOP's "02 JD Standards": internal only, reached only by RFQ users. Withdrawn or not on JDSN: the SOP says stop and ask
# SASH, so the drawings that reference it are held back (status shows why).
class RfqStandard < ApplicationRecord
  STATUSES = %w[pending active withdrawn not_found failed].freeze

  has_many :drawing_standards, class_name: "RfqDrawingStandard", dependent: :destroy
  has_many :drawings, through: :drawing_standards, source: :rfq_drawing
  has_one_attached :file

  validates :code, presence: true, uniqueness: true
  validates :prefix, presence: true
  validates :status, inclusion: { in: STATUSES }

  scope :to_fetch, -> { where(status: %w[pending failed]) }

  # "JDM H30" from what a drawing writes ("JDM H30", "JDM-H30", "JDS-G113", "jdh 612"): prefix + space + code.
  def self.normalize(reference)
    text = reference.to_s.upcase.squish.delete_suffix(".").delete_suffix(",")
    match = text.match(/\A(JD[A-Z]{0,3})[\s-]*([A-Z]{0,3}-?\d{1,5}[A-Z]?)\z/) or return nil
    "#{match[1]} #{match[2].delete('-')}"
  end

  # Usable for the requirement note: on JDSN, Active, file downloaded.
  def usable?
    status == "active" && file.attached?
  end
end
