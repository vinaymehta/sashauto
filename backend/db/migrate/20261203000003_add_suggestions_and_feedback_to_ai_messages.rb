# Ask AI: under each answer the follow-up questions the assistant suggests (clicking one asks it), and the user's
# feedback on the answer (up = right, down = not right, with an optional note), for whoever looks after the assistant.
class AddSuggestionsAndFeedbackToAiMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_messages, :suggestions, :jsonb, null: false, default: []
    add_column :ai_messages, :feedback, :string
    add_column :ai_messages, :feedback_note, :text
    add_check_constraint :ai_messages, "feedback IS NULL OR feedback IN ('up', 'down')", name: "ai_messages_feedback_valid"
  end
end
