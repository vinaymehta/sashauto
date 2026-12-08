# RfqStandard status "drawing_practice": a Deere drawing-practice standard written in the title block (JDS-G113), neither
# downloaded nor turned into a note (RfqStandard::DRAWING_PRACTICE).
class AllowDrawingPracticeRfqStandardStatus < ActiveRecord::Migration[8.0]
  def up
    remove_check_constraint :rfq_standards, name: "rfq_standards_status_valid"
    add_check_constraint :rfq_standards, "status IN ('pending', 'active', 'withdrawn', 'not_found', 'failed', 'drawing_practice')",
                         name: "rfq_standards_status_valid"
  end

  def down
    remove_check_constraint :rfq_standards, name: "rfq_standards_status_valid"
    add_check_constraint :rfq_standards, "status IN ('pending', 'active', 'withdrawn', 'not_found', 'failed')",
                         name: "rfq_standards_status_valid"
  end
end
