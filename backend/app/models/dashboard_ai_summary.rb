# One cached Dashboard "AI analysis" card for a business view (Business::VIEWS) and card key.
# Generated daily at 08:00 IST or on demand via Re-analyse (Dashboard::AiSummaryJob, Ai::DashboardInsight).
class DashboardAiSummary < ApplicationRecord
  include AiInsightRecord

  CARDS = %w[summary orders ageing vendors recommended].freeze
  TITLES = {
    "summary" => "AI analysis (overview)",
    "orders" => "Orders & dispatch",
    "ageing" => "Ageing & overdue",
    "vendors" => "Vendors & supply",
    "recommended" => "Recommended actions"
  }.freeze

  validates :business, inclusion: { in: Business::VIEWS }
  validates :card, inclusion: { in: CARDS }, uniqueness: { scope: :business }

  def self.mark_running!(business, cards = CARDS)
    Array(cards).each do |card|
      upsert_by!(business: business, card: card, &:running!)
    end
  end
end
