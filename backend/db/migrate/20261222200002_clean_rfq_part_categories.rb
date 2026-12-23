# Clean-up of the Part Categories saved before the fixed list (rfq_categories): typed by hand or worked out from the
# descriptions, some started with a quote mark, some were cut short or were not a category at all (a brand, a part's
# own name). Every saved value becomes one name of the fixed list, or NULL so an RFQ user picks one (and the RFQ
# preparation fills it from the list again when it can). Each change is printed when the migration runs.
#
# How a saved value is mapped, in this order:
#   1. quote marks, "..." / "…" and extra spaces are taken off; nothing left => NULL;
#   2. the same as a name of the list (any case) => that name;
#   3. MAP below (read top to bottom, first match wins) => its category (nil: NULL, a person picks);
#   4. the words of the list's categories (KEYWORDS: every category name word and its words): the category whose words
#      the value has, the last word counting most ("Housings / Raw Castings" => Castings & Housings);
#   5. anything else => NULL.
class CleanRfqPartCategories < ActiveRecord::Migration[8.1]
  # Values seen (cut short) on the RFQ list, and old automatic categories that are not one kind of part. A value such
  # as "\" Toro Premium La..." (a brand) is mapped by its words (rule 4) when it names a kind of part, else NULL.
  MAP = [
    [ /\Ahousings?\b/i, "Castings & Housings" ],          # "Housings / Raw C..." (raw castings)
    [ /\Aeixo\b/i, "Shafts & Axles" ],                    # "Eixo Charlynn C/ F..." (Portuguese: shaft)
    [ /\band\s+more\z/i, "Mixed Parts" ],                  # old automatic "Seals, Hubs and more": several kinds
    [ /\Amisc(?:ellaneous)?\z/i, "Mixed Parts" ]
  ].freeze

  def up
    categories = select_rows("SELECT name, array_to_string(keywords, '|') FROM rfq_categories ORDER BY name")
                     .map { |name, words| [ name, terms(name, words.to_s.split("|")) ] }
    values = select_values("SELECT DISTINCT part_category FROM rfqs WHERE part_category IS NOT NULL")
    values.each do |old|
      cleaned = clean(old, categories)
      next if cleaned == old

      say "#{old.inspect} => #{cleaned.nil? ? 'NULL (a person picks)' : cleaned.inspect}"
      execute ActiveRecord::Base.sanitize_sql_array([ "UPDATE rfqs SET part_category = ? WHERE part_category = ?", cleaned, old ])
    end
  end

  # The old values were cut short or were not categories: they are not put back.
  def down; end

  private

  def clean(old, categories)
    text = old.to_s.gsub(/["“”‘’`]|(?<!\w)'|'(?!\w)/, " ").gsub(/\.{2,}|…/, " ").squish.sub(/[\s,;:\/&\-]+\z/, "")
    return nil if text.empty?

    same = categories.find { |name, _| name.casecmp?(text) }
    return same.first if same

    rule = MAP.find { |re, _| text.match?(re) }
    return rule.last if rule

    best(text, categories)
  end

  # The category whose words the text has: each word of a term found counts 1, the text's last word 2 more.
  def best(text, categories)
    tokens = words(text)
    return nil if tokens.empty?

    scored = categories.map do |name, terms|
      score = terms.sum do |term|
        next 0 unless tokens.each_cons(term.size).include?(term)

        term.size + (term.last == tokens.last ? 2 : 0)
      end
      [ name, score ]
    end
    top = scored.max_by { |_, score| score }
    top && top.last.positive? ? top.first : nil
  end

  # "Castings & Housings" with [CASTING, HOUSING] => [["casting"], ["housing"]]: the name split at & , / "and", and its words.
  def terms(name, keywords)
    parts = name.split(%r{\s*(?:&|,|/|\band\b)\s*}i) + keywords
    parts.map { |p| words(p) }.reject(&:empty?).uniq
  end

  def words(text)
    text.to_s.downcase.scan(/[[:alpha:]]+(?:-[[:alpha:]]+)*/).map { |w| w.singularize }
  end
end
