# Commodity letter H = Hardware (SASH feedback 22 Dec 2026, point 4: "BOLT is an H word"). With it, "BOLT DOUBLE DISK"
# fits H and D, so the part gets no SASH PN until an RFQ user chooses the letter. Left alone when H is already there
# (added by hand under Commodity letters).
class AddHardwareCommodityLetter < ActiveRecord::Migration[8.1]
  KEYWORDS = %w[BOLT BOLTS NUT NUTS WASHER WASHERS SCREW SCREWS].freeze

  def up
    execute ActiveRecord::Base.sanitize_sql_array([
      "INSERT INTO rfq_commodities (letter, name, keywords, created_at, updated_at) VALUES ('H', 'Hardware (bolts, nuts, washers, screws)', ARRAY[?]::varchar[], now(), now()) ON CONFLICT (letter) DO NOTHING", KEYWORDS
    ])
  end

  def down
    execute "DELETE FROM rfq_commodities WHERE letter = 'H' AND NOT EXISTS (SELECT 1 FROM rfq_lines WHERE commodity_letter = 'H')"
  end
end
