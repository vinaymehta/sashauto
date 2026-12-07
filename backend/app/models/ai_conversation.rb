# An Ask AI conversation of one user: its title (the first question), the business view it was asked in, the messages
# as shown (AiMessage) and the context sent with the next question (`transcript`, OpenAI-compatible messages: the last
# questions and answers only, without the queries and rows behind them, so follow-ups stay cheap; Ai::Assistant).
class AiConversation < ApplicationRecord
  belongs_to :user
  has_many :messages, -> { order(:id) }, class_name: "AiMessage", dependent: :destroy

  validates :title, presence: true, length: { maximum: 200 }

  # A question still being answered.
  def busy?
    messages.where(role: "assistant", status: %w[pending running]).exists?
  end
end
