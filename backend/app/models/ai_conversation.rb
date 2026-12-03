# An Ask AI conversation of one user: its title (the first question), the business view it was asked in, the messages
# as shown (AiMessage) and the full exchange with the model (`transcript`, OpenAI-compatible messages without the
# instructions), sent again as context with each new question.
class AiConversation < ApplicationRecord
  belongs_to :user
  has_many :messages, -> { order(:id) }, class_name: "AiMessage", dependent: :destroy

  validates :title, presence: true, length: { maximum: 200 }

  # A question still being answered.
  def busy?
    messages.where(role: "assistant", status: %w[pending running]).exists?
  end
end
