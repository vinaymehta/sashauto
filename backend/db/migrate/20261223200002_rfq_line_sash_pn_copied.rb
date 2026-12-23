# rfq_lines.sash_pn_copied: a SASH PN copied from the one typed by hand for the same Deere part on another RFQ
# (Rfqs::SashNumbers#typed_before), so only numbers a person really typed are copied (a copy never feeds another copy,
# and clearing the typed one is not undone by its copies). The copies so far carry the note it gives them.
class RfqLineSashPnCopied < ActiveRecord::Migration[8.1]
  def up
    add_column :rfq_lines, :sash_pn_copied, :boolean, default: false, null: false
    execute <<~SQL.squish
      UPDATE rfq_lines SET sash_pn_copied = TRUE
      WHERE sash_pn_source = 'manual' AND sash_pn_note LIKE 'Typed by hand for this part on RFQ %'
    SQL
  end

  def down
    remove_column :rfq_lines, :sash_pn_copied
  end
end
