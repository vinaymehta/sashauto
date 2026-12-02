# A Deere drawing of a quote line, downloaded from the quote line pop-up's Attached Files in JDSN (SOP "01 Deere
# Original"): internal only, reached only by RFQ users through Api::RfqsController#drawing.
class RfqDrawing < ApplicationRecord
  belongs_to :rfq_line
  has_one_attached :file
end
