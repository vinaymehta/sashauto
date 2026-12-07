# SOP Part F: the requirement note a person writes for a standard a drawing references (the standard reference is removed
# from the drawing, this requirement goes back on as a plain note). Blank until written.
class AddRequirementToRfqDrawingStandards < ActiveRecord::Migration[8.1]
  def change
    add_column :rfq_drawing_standards, :requirement, :text
  end
end
