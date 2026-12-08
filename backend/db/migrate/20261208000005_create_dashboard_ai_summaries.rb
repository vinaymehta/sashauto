# Cached daily Dashboard "AI analysis" cards (one row per business view and card, regenerated at 08:00 IST or on
# demand via Re-analyse; Dashboard::AiSummaryJob, Ai::DashboardInsight).
class CreateDashboardAiSummaries < ActiveRecord::Migration[8.1]
  def change
    create_table :dashboard_ai_summaries do |t|
      t.string :business, null: false
      t.string :card, null: false
      t.string :status, null: false, default: "pending"
      t.text :summary
      t.jsonb :points, null: false, default: {}
      t.jsonb :usage, null: false, default: {}
      t.string :provider
      t.string :model
      t.text :error
      t.datetime :generated_at
      t.timestamps
    end

    add_index :dashboard_ai_summaries, %i[business card], unique: true
    add_check_constraint :dashboard_ai_summaries, "business IN ('dtp', 'gmbh', 'all')",
                         name: "dashboard_ai_summaries_business_valid"
    add_check_constraint :dashboard_ai_summaries, "card IN ('summary', 'orders', 'ageing', 'vendors', 'recommended')",
                         name: "dashboard_ai_summaries_card_valid"
    add_check_constraint :dashboard_ai_summaries, "status IN ('pending', 'running', 'done', 'failed')",
                         name: "dashboard_ai_summaries_status_valid"
  end
end
