# Fixes from the RFQ module check of 23 Dec 2026, on the data already there:
# 1. rfq_drawing_standards.requirement_manual: a note a person wrote (Edit note) is never written over by the standards
#    download; the notes edited so far (audit "rfq.requirement_edited") are marked.
# 2. A standard saved under an old spelling of its code ("JDS G113" for JDS-G113): its links move to the right code (or
#    go, when the drawing has both) and the old row goes.
# 3. A sanitised copy whose part has no SASH PN (a test copy, "NS123456_A.pdf" on drawing 59): removed, to be sanitised
#    again once the part has its number.
# 4. RFQs read before missing quote lines were kept (718718: 9 of its 37): the missing lines are added from the stored
#    Quote Line Items file and the RFQ is marked not fully read, so the next sync reads it again
#    (Rfqs::DetailsImport.complete_from_file!); also an RFQ with a listed drawing that was never downloaded.
class RfqAuditFixes < ActiveRecord::Migration[8.1]
  def up
    add_column :rfq_drawing_standards, :requirement_manual, :boolean, default: false, null: false
    RfqDrawingStandard.reset_column_information

    # The audit names the RFQ and the reference, not the drawing: when several drawings of the RFQ have that reference,
    # only those with a note are marked (a blank one may never have been edited, and must still get its note).
    AuditLog.where(action: "rfq.requirement_edited", subject_type: "Rfq").find_each do |log|
      reference = log.metadata.is_a?(Hash) ? log.metadata["reference"] : nil
      next if reference.blank?

      rows = RfqDrawingStandard.joins(rfq_drawing: :rfq_line).where(rfq_lines: { rfq_id: log.subject_id }, reference: reference)
      rows = rows.where.not(requirement: [ nil, "" ]) if rows.count > 1
      rows.update_all(requirement_manual: true)
    end

    RfqStandard.find_each do |old|
      code = RfqStandard.normalize(old.code)
      next if code.nil? || code == old.code || !(right = RfqStandard.find_by(code: code))

      old.drawing_standards.each do |ds|
        if RfqDrawingStandard.exists?(rfq_drawing_id: ds.rfq_drawing_id, rfq_standard_id: right.id)
          ds.delete
        else
          ds.update_columns(rfq_standard_id: right.id)
        end
      end
      old.destroy! if old.drawing_standards.reload.none?
    end

    RfqDrawing.joins(:rfq_line).where(rfq_lines: { sash_pn: [ nil, "" ] }).where.not(sanitised_filename: nil).find_each do |drawing|
      Rfqs::DetailsImport.unsanitise!(drawing)
    end

    Rfq.where(open: true).where.not(details_synced_at: nil).find_each do |rfq|
      Rfqs::DetailsImport.complete_from_file!(rfq)
    end
  end

  def down
    remove_column :rfq_drawing_standards, :requirement_manual
  end
end
