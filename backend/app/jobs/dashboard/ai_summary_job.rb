module Dashboard
  # Generates and stores the cached Dashboard "AI analysis" cards (DashboardAiSummary) for one or all business views
  # (dtp, gmbh, all) and one or all cards. Scheduled daily at 08:00 IST (config/schedule.yml) and run on demand via
  # Re-analyse. Not retried: a retry would re-call the AI provider; the user can click Re-analyse.
  class AiSummaryJob < ApplicationJob
    queue_as :default
    sidekiq_options retry: false

    def perform(business = nil, card = nil)
      return unless AppConfig.ai_assistant_enabled?

      businesses = business ? [ business.to_s ] & Business::VIEWS : Business::VIEWS
      cards = card ? [ card.to_s ] & DashboardAiSummary::CARDS : DashboardAiSummary::CARDS

      businesses.each do |b|
        generate_business(b, cards)
      end
    end

    private

    def generate_business(business, cards)
      stats = Dashboard::Stats.call(business)
      cards.each { |card| generate_card(business, card, stats) }
    rescue StandardError => e
      Rails.logger.error("[dashboard_ai_summary] #{business} stats failed: #{e.class}: #{e.message}")
      cards.each do |card|
        DashboardAiSummary.upsert_by!(business: business, card: card) do |r|
          r.fail!("Could not gather Dashboard figures (#{e.class.name.demodulize}).")
        end
      end
    end

    def generate_card(business, card, stats)
      record = DashboardAiSummary.upsert_by!(business: business, card: card, &:running!)
      result = Ai::DashboardInsight.call(business: business, card: card, stats: stats)
      record.complete!(result)
    rescue Ai::ChatClient::Error => e
      record&.fail!(e.message)
    rescue StandardError => e
      Rails.logger.error("[dashboard_ai_summary] #{business}/#{card} failed: #{e.class}: #{e.message}")
      record&.fail!("Something went wrong while generating analysis (#{e.class.name.demodulize}). Please try again.")
    end
  end
end
