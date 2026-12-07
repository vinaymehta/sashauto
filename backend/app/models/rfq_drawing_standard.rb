# A Deere standard reference on one RFQ drawing ("MATERIAL PER JDM H30"): which standard, as the drawing writes it.
class RfqDrawingStandard < ApplicationRecord
  belongs_to :rfq_drawing
  belongs_to :rfq_standard

  validates :reference, presence: true
end
