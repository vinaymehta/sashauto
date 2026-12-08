# Cached one-call AI insights per part (shared across businesses; Ai::PartInsightJob, Ai::PartInsight).
class CreatePartAiInsights < ActiveRecord::Migration[8.1]
  def change
    create_table :part_ai_insights do |t|
      t.string :part_number, null: false
      t.string :status, null: false, default: "pending"
      t.text :summary
      t.jsonb :points, null: false, default: []
      t.jsonb :usage, null: false, default: {}
      t.string :provider
      t.string :model
      t.text :error
      t.datetime :generated_at
      t.timestamps
    end

    add_index :part_ai_insights, :part_number, unique: true
    add_check_constraint :part_ai_insights, "status IN ('pending', 'running', 'done', 'failed')",
                         name: "part_ai_insights_status_valid"
  end
end
