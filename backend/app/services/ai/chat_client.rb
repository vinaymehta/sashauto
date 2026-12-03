require "net/http"

module Ai
  # The AI model behind the assistant, any provider that speaks the OpenAI-compatible Chat Completions format
  # (POST <base_url>/chat/completions, tools as functions): DeepSeek (the default), OpenAI, Google Gemini, OpenRouter, a
  # local Ollama, or any other such endpoint. Which one is a setting (Admin Settings → AI assistant, else .env:
  # AI_PROVIDER, AI_API_KEY, AI_MODEL, AI_BASE_URL, AI_REASONING_EFFORT), so the provider changes without code changes.
  # There is no default provider: until one is chosen the assistant is off.
  #
  #   Ai::ChatClient.new.complete(messages: [...], tools: [...])   # => { message:, finish_reason:, usage: }
  #
  # `message` is the assistant message as the provider returned it (content, tool_calls; with DeepSeek's thinking mode
  # also reasoning_content, which must go back in later requests when tools are used: PRESETS keep_reasoning).
  class ChatClient
    class Error < StandardError; end

    # Known providers: their address and default model. Any other OpenAI-compatible endpoint: "custom" + AI_BASE_URL.
    PRESETS = {
      "deepseek" => { base_url: "https://api.deepseek.com", model: "deepseek-flash", keep_reasoning: true }, # model when AI_MODEL is blank
      "openai" => { base_url: "https://api.openai.com/v1" },
      "gemini" => { base_url: "https://generativelanguage.googleapis.com/v1beta/openai" },
      "openrouter" => { base_url: "https://openrouter.ai/api/v1" },
      "ollama" => { base_url: "http://localhost:11434/v1" },
      "custom" => {}
    }.freeze
    RETRIES = 2
    TIMEOUT = 180

    attr_reader :provider, :model

    def initialize
      @provider = AppConfig.ai_provider
      raise Error, "The AI assistant is not set up: no AI provider chosen (Admin Settings → AI assistant)." unless PRESETS.key?(@provider)

      preset = PRESETS.fetch(@provider)
      @base_url = (AppConfig.ai_base_url.presence || preset[:base_url]).to_s.delete_suffix("/")
      @model = AppConfig.ai_model.presence || preset[:model]
      @api_key = AppConfig.ai_api_key
      @keep_reasoning = preset[:keep_reasoning] == true
      raise Error, "The AI assistant is not set up: AI_API_KEY is missing." if @api_key.blank? && @provider != "ollama"
      raise Error, "The AI assistant is not set up: no address for provider #{@provider} (AI_BASE_URL)." if @base_url.blank?
      raise Error, "The AI assistant is not set up: no model for provider #{@provider} (AI_MODEL)." if @model.blank?
    end

    def complete(messages:, tools: nil)
      body = { model: @model, messages: messages, max_tokens: AppConfig.ai_max_tokens }
      body[:tools] = tools if tools.present?
      effort = AppConfig.ai_reasoning_effort
      body[:reasoning_effort] = effort if effort.present?
      data = post(body)
      raise Error, "The AI provider sent an unexpected answer." unless data.is_a?(Hash)

      choice = data.dig("choices", 0) or raise Error, "The AI provider answered without a message."
      message = choice["message"].slice("role", "content", "tool_calls", "reasoning_content")
      message.delete("reasoning_content") unless @keep_reasoning
      message["role"] ||= "assistant"
      { message: message.compact, finish_reason: choice["finish_reason"], usage: data["usage"] || {} }
    end

    private

    # POSTs the request; retries a rate limit (429), a server error (5xx) or a network failure up to RETRIES times.
    def post(body)
      uri = URI("#{@base_url}/chat/completions")
      attempts = 0
      loop do
        attempts += 1
        response = begin
          send_request(uri, body)
        rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNRESET, Errno::ECONNREFUSED, SocketError => e
          raise Error, "The AI provider could not be reached (#{e.class.name.demodulize})." if attempts > RETRIES

          sleep(2**attempts)
          next
        end
        code = response.code.to_i
        return parse(response.body) if code.between?(200, 299)
        raise Error, "The AI provider refused the request (HTTP #{code}): #{error_text(response.body)}" unless (code == 429 || code >= 500) && attempts <= RETRIES

        sleep(2**attempts)
      end
    end

    def send_request(uri, body)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 20, read_timeout: TIMEOUT) do |http|
        request = Net::HTTP::Post.new(uri)
        request["Content-Type"] = "application/json"
        request["Authorization"] = "Bearer #{@api_key}" if @api_key.present?
        request.body = body.to_json
        http.request(request)
      end
    end

    def parse(text)
      JSON.parse(text)
    rescue JSON::ParserError
      raise Error, "The AI provider sent an answer that is not JSON."
    end

    # The provider's reason for refusing: {"error": {"message": …}}, {"message": …}, or (Google) a list of such objects.
    def error_text(body)
      parsed = JSON.parse(body)
      parsed = parsed.first if parsed.is_a?(Array)
      return body.to_s.first(300) unless parsed.is_a?(Hash)

      error = parsed["error"]
      (error.is_a?(Hash) ? error["message"] : error).presence&.to_s&.first(300) || parsed["message"].presence&.to_s&.first(300) || body.to_s.first(300)
    rescue JSON::ParserError
      body.to_s.first(300)
    end
  end
end
