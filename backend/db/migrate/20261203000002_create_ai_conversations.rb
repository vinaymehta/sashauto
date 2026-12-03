# AI assistant (Ask AI): each user's conversations (the full exchange with the model in `transcript`, for the next
# question's context) and their messages as shown (question, answer, the queries run to find it, tokens used).
class CreateAiConversations < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_conversations do |t|
      t.references :user, null: false, foreign_key: true
      t.string :title, null: false
      t.string :business
      t.jsonb :transcript, null: false, default: []
      t.timestamps
    end
    add_index :ai_conversations, %i[user_id updated_at]

    create_table :ai_messages do |t|
      t.references :ai_conversation, null: false, foreign_key: true
      t.string :role, null: false
      t.text :content
      t.string :status, null: false, default: "done"
      t.jsonb :steps, null: false, default: []
      t.text :error
      t.jsonb :usage, null: false, default: {}
      t.string :provider
      t.string :model
      t.timestamps
    end
    add_check_constraint :ai_messages, "role IN ('user', 'assistant')", name: "ai_messages_role_valid"
    add_check_constraint :ai_messages, "status IN ('pending', 'running', 'done', 'failed')", name: "ai_messages_status_valid"
  end
end
