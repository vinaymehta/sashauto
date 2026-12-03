# Answers one Ask AI question in the background (Ai::Assistant), so the request that asked returns at once and the page
# follows the progress. Not retried: a retry would ask the provider (and run the queries) again; the user can ask again.
class AiAnswerJob < ApplicationJob
  queue_as :default
  sidekiq_options retry: false

  def perform(message_id)
    message = AiMessage.find_by(id: message_id, role: "assistant", status: "pending") or return
    Ai::Assistant.new(message).call
  rescue Ai::ChatClient::Error => e
    message&.update!(status: "failed", error: e.message.first(1000))
  rescue StandardError => e
    message&.update!(status: "failed", error: "Something went wrong while answering (#{e.class.name.demodulize}). Please try again.")
    raise
  end
end
