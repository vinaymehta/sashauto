# One RFQ part sent to one supplier (client feedback 22 Dec 2026, point 11; Rfqs::SupplierSend): who sent it and when,
# and exactly what went: the SASH PN, the part category, EAU and unit, and the sanitised drawings attached (`files`:
# [{ "drawing_id", "name" }]). The parts of one email to one supplier share `batch` (RfqSupplierMailer). Never a Deere
# PN, description or RFQ number. What the user changed in the email at "Review and send" (point 4, 24 Dec 2026) is kept
# too: `subject`, `cc`, `intro` / `closing` (the text above / below the parts), blank when left as it was, and
# `removed_files`: the part's sanitised drawings the user chose not to attach ([{ "drawing_id", "name" }]).
# Point 8 (25 Dec 2026): `eau` is the EAU the user chose to send (the part's own unless changed at the review) and
# `company_intro` whether the email carried the SASH company introduction (the first email to this supplier).
class RfqSupplierSend < ApplicationRecord
  belongs_to :rfq_line
  belongs_to :vendor
  belongs_to :sent_by, class_name: "User", optional: true

  validates :sent_at, :batch, :sash_pn, :recipients, presence: true

  def file_names
    Array(files).map { |f| f["name"] }
  end

  def removed_file_names
    Array(removed_files).map { |f| f["name"] }
  end

  def cc_list
    cc.to_s.split(/\s*,\s*/).reject(&:empty?)
  end
end
