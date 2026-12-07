module Api
  # Ask AI: each user's conversations with the AI assistant on the data they may see (Ai::Assistant). Asking saves the
  # question, queues the answer (AiAnswerJob) and returns at once; the page polls the conversation until the answer is
  # done, showing the queries as they run. Only the user's own conversations; only when the assistant is set up
  # (AppConfig.ai_assistant_enabled?) and the user can see some data it reads (Ai::Catalog.views_for).
  class AssistantController < ApplicationController
    before_action :require_assistant
    before_action :load_conversation, only: %i[show ask destroy feedback]
    rate_limit to: 40, within: 1.hour, only: %i[create ask], store: RATE_LIMIT_STORE, by: -> { current_user.id },
               with: -> { render_error "Too many questions in a short time. Try again in a while.", :too_many_requests }

    # GET /api/assistant: whether it is set up, which provider and model, and the user's latest conversations.
    def index
      conversations = current_user_conversations.order(updated_at: :desc).limit(50)
      render json: { data: { provider: AppConfig.ai_provider, model: chat_model, views: Ai::Catalog.views_for(current_user),
                             conversations: conversations.map { |c| { id: c.id, title: c.title, business: c.business, updated_at: c.updated_at } } } }
    end

    def show
      render json: { data: conversation_json(@conversation) }
    end

    # POST /api/assistant { question, title }: a new conversation with this first question. `title` (optional): its name in
    # the history (an AI insights button gives a short one, e.g. "Dashboard insights"); else the question.
    def create
      question = question_param or return
      title = params[:title].to_s.squish.presence || question.squish
      conversation = current_user_conversations.create!(title: title.first(120), business: current_business)
      ask_in(conversation, question)
    end

    # POST /api/assistant/:id/ask { question }: the next question of a conversation.
    def ask
      question = question_param or return
      return render_error("The previous question is still being answered.", :conflict) if @conversation.busy?

      @conversation.update!(business: current_business)
      ask_in(@conversation, question)
    end

    def destroy
      @conversation.destroy!
      head :no_content
    end

    # POST /api/assistant/:id/feedback { message_id, rating: up | down | "" (take back), note }: whether an answer was right.
    def feedback
      message = @conversation.messages.where(role: "assistant", status: "done").find(params.require(:message_id))
      rating = params[:rating].to_s
      return render_error("Rating is up, down or blank.", :unprocessable_content) unless [ "", "up", "down" ].include?(rating)

      message.update!(feedback: rating.presence, feedback_note: rating == "down" ? params[:note].to_s.strip.first(2000).presence : nil)
      audit("assistant.feedback", subject: @conversation, message_id: message.id, rating: rating.presence)
      render json: { data: conversation_json(@conversation.reload) }
    end

    private

    def require_assistant
      return render_error("The AI assistant is not set up.", :not_found) unless AppConfig.ai_assistant_enabled?
      return render_error("You have no access to Ask AI.", :forbidden) unless current_user.assistant_access?

      render_error("You have no access to any data the assistant can read.", :forbidden) if Ai::Catalog.views_for(current_user).empty?
    end

    def current_user_conversations
      AiConversation.where(user: current_user)
    end

    def load_conversation
      @conversation = current_user_conversations.find(params[:id])
    end

    def question_param
      question = params[:question].to_s.strip
      return question if question.present? && question.length <= 4000

      render_error(question.empty? ? "Type a question." : "The question is too long (at most 4,000 characters).", :unprocessable_content)
      nil
    end

    def ask_in(conversation, question)
      conversation.messages.create!(role: "user", content: question)
      answer = conversation.messages.create!(role: "assistant", status: "pending")
      AiAnswerJob.perform_later(answer.id)
      audit("assistant.asked", subject: conversation, business: current_business, length: question.length)
      render json: { data: conversation_json(conversation.reload) }, status: :created
    end

    def chat_model
      AppConfig.ai_model.presence || Ai::ChatClient::PRESETS.dig(AppConfig.ai_provider, :model)
    end

    def conversation_json(conversation)
      { id: conversation.id, title: conversation.title, business: conversation.business, updated_at: conversation.updated_at,
        busy: conversation.busy?,
        messages: conversation.messages.map do |m|
          { id: m.id, role: m.role, content: m.content, status: m.status, steps: m.steps, error: m.error, provider: m.provider,
            model: m.model, usage: m.usage, suggestions: m.suggestions, feedback: m.feedback, feedback_note: m.feedback_note,
            created_at: m.created_at, updated_at: m.updated_at }
        end }
    end
  end
end
