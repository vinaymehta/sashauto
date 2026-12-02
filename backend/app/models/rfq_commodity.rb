# A commodity letter for new SASH part numbers (SOP Part E): one letter per commodity, decided by the words of the part
# description (keywords). A setting the RFQ users keep on the RFQs page (Commodity letters): a new commodity is one new
# row. I and O are never used (they look like 1 and 0); a letter some part's SASH PN is built with cannot be removed.
class RfqCommodity < ApplicationRecord
  before_validation do
    self.letter = letter.to_s.strip.upcase
    self.name = name.to_s.squish
    self.keywords = Array(keywords).map { |k| k.to_s.squish.upcase }.reject(&:empty?).uniq.first(30)
  end

  validates :letter, format: { with: /\A[A-HJ-NP-Z]\z/, message: "must be one letter A-Z, not I or O" }, uniqueness: true
  validates :name, presence: true, length: { maximum: 100 }
  validate { errors.add(:keywords, "need at least one word") if keywords.empty? }
  validate { errors.add(:keywords, "are each at most 40 characters") if keywords.any? { |k| k.length > 40 } }

  def in_use?
    RfqLine.where(commodity_letter: letter).exists?
  end
end
