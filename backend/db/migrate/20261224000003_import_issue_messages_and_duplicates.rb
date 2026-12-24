# Open import issues of vendor workbooks (skipped / unreadable rows): their text rewritten as the import now writes it
# (what is wrong, what the import did, what to do), and the same part open in several files closed but the latest
# issue (resolution "replaced", as a later import now does).
class ImportIssueMessagesAndDuplicates < ActiveRecord::Migration[8.1]
  KINDS = %w[skipped unreadable].freeze

  def up
    ImportIssue.reset_column_information
    issues = ImportIssue.where(status: "open", kind: KINDS).order(:id).to_a
    # The row's problems as an import now finds them (nothing it writes is kept).
    issues.each do |issue|
      message = nil
      ImportIssue.transaction(requires_new: true) do
        result = Vendors::Importer.import_row(issue.row_data.to_h.symbolize_keys.slice(*Vendors::Importer::COLUMNS.keys))
        message = Vendors::Importer.issue_message(result.problems) if result.problems.any?
        raise ActiveRecord::Rollback
      end
      issue.update_columns(message: message) if message
    end

    # The latest issue of each part stays open.
    issues.group_by { |i| i.row_data["part_number"].to_s.upcase.gsub(/\s/, "") }.each do |part, list|
      next if part.blank? || list.size < 2

      latest = list.max_by { |i| [ i.created_at, i.id ] }
      ImportIssue.where(id: list.map(&:id) - [ latest.id ])
                 .update_all(status: "resolved", resolution: "replaced", resolved_at: Time.current, updated_at: Time.current)
    end
  end

  def down
    ImportIssue.where(status: "resolved", resolution: "replaced", resolved_by_id: nil)
               .update_all(status: "open", resolution: nil, resolved_at: nil, updated_at: Time.current)
  end
end
