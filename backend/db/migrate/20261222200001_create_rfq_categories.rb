# The fixed list of Part Categories for the RFQ tracker (RFQs page → Part categories): an RFQ's category is picked from
# it, never typed freely. Each category has words that pick it from the RFQ and part descriptions (Rfqs::PartCategory).
# A name is unique whatever its case. The names go into the procurement email subject, so none carries a Deere name,
# programme or part number.
class CreateRfqCategories < ActiveRecord::Migration[8.1]
  SEED = [
    [ "Bearings & Bushings", %w[BEARING BUSHING] ],
    [ "Belts", %w[BELT] ],
    [ "Blades", %w[BLADE] ],
    [ "Bolts & Fasteners", %w[BOLT SCREW NUT WASHER PIN SPACER CLAMP RIVET HARDWARE FASTENER] ],
    [ "Caps & Plugs", %w[CAP PLUG] ],
    [ "Castings & Housings", %w[CASTING HOUSING] ],
    [ "Chains & Sprockets", %w[CHAIN SPROCKET] ],
    [ "Chisels", %w[CHISEL] ],
    [ "Clutches & Hubs", %w[CLUTCH HUB] ],
    [ "Coolers & Radiators", %w[COOLER RADIATOR CONDENSER] ],
    [ "Couplings", %w[COUPLING COUPLER] ],
    [ "Cutterbars", [ "CUTTERBAR", "CUTTER BAR" ] ],
    [ "Discs & Coulters", %w[DISC DISK COULTER COLTER] ],
    [ "Doors", %w[DOOR] ],
    [ "Filters", %w[FILTER] ],
    [ "Fingers & Tines", %w[FINGER TINE] ],
    [ "Gears", %w[GEAR PINION] ],
    [ "Glass", %w[GLASS WINDOW WINDSHIELD] ],
    [ "Guards", %w[GUARD] ],
    [ "Hoses & Fittings", %w[HOSE FITTING] ],
    [ "Knives & Sections", %w[KNIFE SECTION] ],
    [ "Lamps & Lights", %w[LAMP LIGHT BULB] ],
    [ "Mixed Parts", [] ],
    [ "Paddles", %w[PADDLE] ],
    [ "Rollers", %w[ROLLER] ],
    [ "Seals & Gaskets", %w[SEAL GASKET O-RING] ],
    [ "Sensors & Switches", %w[SENSOR SWITCH] ],
    [ "Shafts & Axles", %w[SHAFT AXLE HALFSHAFT EIXO] ],
    [ "Shoes", %w[SHOE] ],
    [ "Spindles", %w[SPINDLE] ],
    [ "Springs", %w[SPRING] ],
    [ "Sweeps & Shovels", %w[SWEEP SHOVEL] ],
    [ "Wear Parts", [ "WEAR PART", "WEAR PLATE" ] ],
    [ "Wheels & Tires", %w[WHEEL TIRE TYRE RIM] ],
    [ "Wiring Harnesses", %w[HARNESS WIRING WIRE CABLE] ]
  ].freeze

  def up
    create_table :rfq_categories do |t|
      t.string :name, null: false
      t.string :keywords, array: true, null: false, default: []
      t.timestamps
    end
    add_index :rfq_categories, "lower(name)", unique: true, name: "index_rfq_categories_on_lower_name"

    now = Time.current
    SEED.each do |name, keywords|
      words = keywords.empty? ? "'{}'::varchar[]" : ActiveRecord::Base.sanitize_sql_array([ "ARRAY[?]::varchar[]", keywords ])
      execute ActiveRecord::Base.sanitize_sql_array([
        "INSERT INTO rfq_categories (name, keywords, created_at, updated_at) VALUES (?, #{words}, ?, ?)", name, now, now
      ])
    end
  end

  def down
    drop_table :rfq_categories
  end
end
