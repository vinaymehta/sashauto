# A Deere standard referenced by RFQ drawings (SOP Part F), downloaded from JDSN's Engineering Standards page into the
# SOP's "02 JD Standards": internal only, reached only by RFQ users. Withdrawn or not on JDSN: the SOP says stop and ask
# SASH, so the drawings that reference it are held back (status shows why).
class RfqStandard < ApplicationRecord
  STATUSES = %w[pending active withdrawn not_found failed drawing_practice].freeze
  # Deere's drawing-practice standards: written in the title block of every drawing (e.g. "2026-07-15 JDS-G113 METRIC"),
  # not a requirement for the supplier. The title block is blanked by the sanitiser, so they are neither downloaded nor
  # turned into a note (status drawing_practice). Decided with SASH on 2026-12-08.
  DRAWING_PRACTICE = %w[JDS-G113].freeze
  # Prefixes JDSN lists with a hyphen ("JDS-G - John Deere Enterprise Standard"): their numbers read "JDS-G113.1".
  HYPHEN_PREFIXES = %w[JDS-G JDS-D].freeze

  has_many :drawing_standards, class_name: "RfqDrawingStandard", dependent: :destroy
  has_many :drawings, through: :drawing_standards, source: :rfq_drawing
  has_one_attached :file

  validates :code, presence: true, uniqueness: true
  validates :prefix, presence: true
  validates :status, inclusion: { in: STATUSES }

  scope :to_fetch, -> { where(status: %w[pending failed]) }

  # The code as JDSN lists it, from what a drawing writes: "JDM H30" ("JDM-H30", "jdm h30"), "JDH 612", and for the
  # hyphen prefixes "JDS-G113" ("JDS G113", "JDS-G 113").
  def self.normalize(reference)
    text = reference.to_s.upcase.squish.delete_suffix(".").delete_suffix(",")
    if (hyphen = text.match(/\AJDS[\s-]*([GD])[\s-]*(\d{1,5}[A-Z0-9.]*)\z/))
      return "JDS-#{hyphen[1]}#{hyphen[2]}"
    end
    match = text.match(/\A(JD[A-Z]{0,3})[\s-]*([A-Z]{0,3}-?\d{1,5}[A-Z]?)\z/) or return nil
    "#{match[1]} #{match[2].delete('-')}"
  end

  # The prefix entry on JDSN's Standards by Prefix list: "JDS-G" for JDS-G113, "JDM" for JDM H30.
  def self.prefix_of(code)
    HYPHEN_PREFIXES.find { |p| code.start_with?(p) } || code.split.first
  end

  def drawing_practice?
    DRAWING_PRACTICE.include?(code)
  end

  # Usable for the requirement note: on JDSN, Active, file downloaded.
  def usable?
    status == "active" && file.attached?
  end
end
