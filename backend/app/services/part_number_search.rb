# Part number search (client feedback 23 Dec 2026, point 7): a typed part number finds the part with or without Deere's
# JX, and whatever spaces, dashes or dots either side has: "a22628", "A-22628" and "JX A22628" all find JXA22628, and
# "JXA22628" finds a vendor part stored as "A22628". Compared by letters and digits only, upper case
# (SashPartNumber.bare), anywhere inside the stored number.
#
# The searches keep their plain ILIKE of the typed text; this adds the letters-and-digits match only when the typed text
# has something to drop (a JX, a space, a dash, a dot), so a plain search costs nothing more.
#
#   PartNumberSearch.core("jx a-22628")                                   # => "A22628"
#   PartNumberSearch.sql(%w[products.part_number], "jx a-22628")           # => "regexp_replace(...) LIKE :pn"
#   scope.where(PartNumberSearch.widen("part_number ILIKE :t", %w[part_number], q), t: like, **PartNumberSearch.binds(q))
module PartNumberSearch
  module_function

  # The letters and digits of the typed text, upper case, without a leading JX: "jx a-22628" => "A22628".
  def core(term)
    bare = SashPartNumber.bare(term)
    bare.length > 2 && bare.start_with?("JX") ? bare.delete_prefix("JX") : bare
  end

  # SQL matching any of `columns` by `core(term)` (bind :pn, see #binds), or nil when the typed text's plain ILIKE already
  # finds the same (nothing to drop from it) or it has fewer than 3 letters and digits.
  def sql(columns, term)
    pn = core(term)
    return nil if pn.length < 3 || pn == term.to_s.strip.upcase

    "(#{Array(columns).map { |c| "#{Rfqs::SashNumbers.bare_sql(c)} LIKE :pn" }.join(' OR ')})"
  end

  # `condition` (the search's own ORs) with the part number match added (#sql), when there is one.
  def widen(condition, columns, term)
    extra = sql(columns, term)
    extra ? "#{condition} OR #{extra}" : condition
  end

  # The same in Ruby, for lists searched in memory: does the part number `value` hold `core(term)`?
  def match?(value, term)
    pn = core(term)
    pn.length >= 3 && SashPartNumber.bare(value).include?(pn)
  end

  # The bind of #sql. Always given: an unused named bind is ignored.
  def binds(term)
    { pn: "%#{core(term)}%" }
  end
end
