# A Part Category of the RFQ tracker (SOP Part C: "Short name, e.g. Sweeps, Coolers, Bearings"): the fixed list an RFQ's
# category is picked from (RFQs page → Part categories, or "Add a new category" in the dropdown). Its words (keywords,
# and the words of its name) pick it from the descriptions (Rfqs::PartCategory). A name is unique whatever its case and
# goes into the procurement email subject, so it never carries a Deere name, programme or part number.
class RfqCategory < ApplicationRecord
  # Deere's names and programmes, and part-number-like codes (JXN182059, R273750), never in a name.
  DEERE = /\b(?:john\s+deere|deere|j\.?d\.?|jx|jdsn|essentials?|wave\s*\d+|value[-\s]*tiered|dtp)\b|\b[a-z]{0,3}\d{3,}\b/i

  before_validation do
    self.name = name.to_s.gsub(/["“”‘’`]/, " ").squish
    self.keywords = Array(keywords).map { |k| k.to_s.squish.upcase }.reject(&:empty?).uniq.first(30)
  end

  validates :name, presence: true, length: { maximum: 60 }, uniqueness: { case_sensitive: false }
  validate { errors.add(:name, "must not carry a Deere name, programme or part number") if name.match?(DEERE) }
  validate { errors.add(:keywords, "are each at most 40 characters") if keywords.any? { |k| k.length > 40 } }

  scope :ordered, -> { order(Arel.sql("lower(name)")) }

  # The category of the list `name` is (any case), or nil.
  def self.named(name)
    where("lower(name) = lower(?)", name.to_s.squish).first if name.present?
  end

  # The category of `categories` whose words the text has: each word of a term (a part of the name between & , / "and",
  # or a keyword) found counts 1 a word, and the text's last word 2 more (in "Knife guards" the guard decides). nil
  # when none has any word of the text. Ties go to the first in the list.
  def self.best_for(text, categories)
    tokens = words(text)
    return nil if tokens.empty?

    scored = categories.map { |c| [ c, c.terms.sum { |t| tokens.each_cons(t.size).include?(t) ? t.size + (t.last == tokens.last ? 2 : 0) : 0 } ] }
    top = scored.max_by { |_, score| score }
    top&.last.to_i.positive? ? top.first : nil
  end

  def self.words(text)
    text.to_s.downcase.scan(/[[:alpha:]]+(?:-[[:alpha:]]+)*/).map(&:singularize)
  end

  def terms
    @terms ||= (name.split(%r{\s*(?:&|,|/|\band\b)\s*}i) + keywords).map { |t| self.class.words(t) }.reject(&:empty?).uniq
  end

  def used
    Rfq.where("lower(part_category) = lower(?)", name).count
  end
end
