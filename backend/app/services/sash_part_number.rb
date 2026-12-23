# SASH's own part number (Products' SASH part, an RFQ part's SASH PN) is what suppliers see, so it must never be the
# part's own Deere part number (SASH feedback 22 Dec 2026, point 2: "never accept a SASH PN that is the same as the
# Deere PN"). Spaces, dashes and upper/lower case do not count: "jxre-321692" is the same as "JXRE321692".
#
#   SashPartNumber.problem("JXRE321692", "JXRE321692")   # => "JXRE321692 is the same as the Deere part number"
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

    "#{number} is the same as the Deere part number" if sash == bare(deere_pn)
  end
end
