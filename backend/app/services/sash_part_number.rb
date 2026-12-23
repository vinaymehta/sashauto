# SASH's own part number (Products' SASH part, an RFQ part's SASH PN) is what suppliers see, so it must never be the
# part's own Deere part number (SASH feedback 22 Dec 2026, point 2: "never accept a SASH PN that is the same as the
# Deere PN"). Spaces, dashes and upper/lower case do not count: "jxre-321692" is the same as "JXRE321692".
#
#   SashPartNumber.problem("JXRE321692", "JXRE321692")   # => "JXRE321692 is the same as the Deere part number"
#   SashPartNumber.problem("RE321692", "JXRE321692")     # => "RE321692 carries the Deere part number RE321692"
#   SashPartNumber.problem("ERD296123", "JXRE321692")    # => nil
module SashPartNumber
  module_function

  # Letters and digits only, upper case: "JXRE 321692" and "jxre-321692" are the same number.
  def bare(value)
    value.to_s.upcase.gsub(/[^A-Z0-9]/, "")
  end

  # Why `number` cannot be SASH's part number for the Deere part `deere_pn`, or nil when it can: it is the Deere number,
  # or carries it, with or without Deere's JX ("R114282" and "SA-R114282" for JXR114282: the supplier reads Deere's
  # number either way). A core shorter than 4 characters is not looked for inside (it would match by chance).
  def problem(number, deere_pn)
    sash = bare(number)
    return "no SASH PN" if sash.empty?

    own = bare(deere_pn)
    return "#{number} is the same as the Deere part number" if sash == own

    core = own.delete_prefix("JX")
    "#{number} carries the Deere part number #{core}" if own.present? && (sash.include?(own) || (core.length >= 4 && sash.include?(core)))
  end
end
