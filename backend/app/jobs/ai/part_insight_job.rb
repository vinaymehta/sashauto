module Ai
  # Generates and stores one part's cached AI insight (PartAiInsight, shared across businesses).
  # Not retried: a retry would re-call the AI provider; the user can click Refresh.
  class PartInsightJob < ApplicationJob
    queue_as :default
    sidekiq_options retry: false

    def perform(part_number)
      return unless AppConfig.ai_assistant_enabled?

      part = OrderRows::Normalizer.part_number(part_number)
      return if part.blank?

      record = PartAiInsight.upsert_by!(part_number: part, &:running!)
      result = Ai::PartInsight.call(part_number: part)
      record.complete!(result)
    rescue Ai::ChatClient::Error => e
      record&.fail!(e.message)
    rescue StandardError => e
      record&.fail!("Something went wrong while generating insights (#{e.class.name.demodulize}). Please try again.")
      raise
    end
  end
end
