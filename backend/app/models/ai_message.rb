# One message of an Ask AI conversation: the user's question, or the assistant's answer with its status (pending →
# running → done / failed), the queries it ran to find it (`steps`: purpose, sql, row_count, truncated or error), the
# provider and model that answered and the tokens used.
class AiMessage < ApplicationRecord
  ROLES = %w[user assistant].freeze
  STATUSES = %w[pending running done failed].freeze

  belongs_to :ai_conversation, touch: true

  validates :role, inclusion: { in: ROLES }
  validates :status, inclusion: { in: STATUSES }
  validates :content, length: { maximum: 4000 }, if: -> { role == "user" }
end
