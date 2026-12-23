# One RFQ part sent to one supplier (client feedback 22 Dec 2026, point 11; Rfqs::SupplierSend): who sent it and when,
# and exactly what went: the SASH PN, the part category, EAU and unit, and the sanitised drawings attached (`files`:
# [{ "drawing_id", "name" }]). The parts of one email to one supplier share `batch` (RfqSupplierMailer). Never a Deere
# PN, description or RFQ number.
class RfqSupplierSend < ApplicationRecord
  belongs_to :rfq_line
  belongs_to :vendor
  belongs_to :sent_by, class_name: "User", optional: true

  validates :sent_at, :batch, :sash_pn, :recipients, presence: true

  def file_names
    Array(files).map { |f| f["name"] }
  end
end
