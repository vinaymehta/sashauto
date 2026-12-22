# SASH's own part number (Products' SASH part, an RFQ part's SASH PN) is what suppliers see, so it must never be or
# carry a Deere part number (SASH feedback 22 Dec 2026, point 2): not the part's own Deere number, not anything that
# starts with JX or holds the Deere number's digits, and not another Deere part's number (in Products or an RFQ).
#
#   SashPartNumber.problem("JXRE321692", "JXRE321692")   # => "JXRE321692 is the Deere part number itself"
#   SashPartNumber.problem("ERD296123", "JXRE321692")    # => nil
module SashPartNumber
  module_function

  # Letters and digits only, upper case: "JXRE 321692" and "jxre-321692" are the same number.
  def bare(value)
    value.to_s.upcase.gsub(/[^A-Z0-9]/, "")
  end

  # Why `number` cannot be SASH's part number for the Deere part `deere_pn`, or nil when it can.
  def problem(number, deere_pn)
    sash = bare(number)
    return "no SASH PN" if sash.empty?

    own = bare(deere_pn)
    return "#{number} is the Deere part number itself" if own.present? && sash == own
    return "#{number} starts with JX, like a Deere part number" if sash.start_with?("JX")

    core = own.delete_prefix("JX")
    return "#{number} carries the Deere part number #{deere_pn}" if core.length >= 4 && sash.include?(core)

    other = deere_part(sash)
    "#{number} is Deere part #{other}'s number" if other
  end

  # The Deere part (in Products or an RFQ) whose number this bare number is, or nil.
  def deere_part(sash)
    same = "regexp_replace(upper(part_number), '[^A-Z0-9]', '', 'g') = ?"
    Product.where(same, sash).pick(:part_number) || RfqLine.where(same, sash).pick(:part_number)
  end
end
