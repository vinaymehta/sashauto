module Ai
  # Shared single-call JSON completion helper for pre-fed AI insight services (Ai::DashboardInsight, Ai::PartInsight).
  module JsonInsight
    module_function

    def complete(system:, user:, client: nil)
      raise ChatClient::Error, "The AI assistant is not set up." unless AppConfig.ai_assistant_enabled?

      client ||= ChatClient.new
      result = client.complete(
        messages: [
          { "role" => "system", "content" => system },
          { "role" => "user", "content" => user }
        ],
        tools: nil
      )
      parsed = parse_json(result.dig(:message, "content"))
      { data: parsed, usage: normalize_usage(result[:usage]), provider: client.provider, model: client.model }
    end

    # Strips markdown ```json fences and extracts a JSON object defensively.
    def parse_json(text)
      cleaned = text.to_s.strip
      cleaned = cleaned.sub(/\A```(?:json)?\s*\r?\n?/i, "").sub(/\r?\n?```\s*\z/, "").strip
      parsed = try_parse(cleaned)
      if parsed.nil? && (start_idx = cleaned.index("{")) && (end_idx = cleaned.rindex("}")) && end_idx > start_idx
        parsed = try_parse(cleaned[start_idx..end_idx])
      end
      raise ChatClient::Error, "The AI provider returned an invalid JSON summary." unless parsed.is_a?(Hash)

      parsed
    end

    def try_parse(raw)
      JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end

    def normalize_usage(raw)
      usage = { "calls" => 1 }
      return usage unless raw.is_a?(Hash)

      raw.each { |k, v| usage[k] = v if v.is_a?(Integer) }
      cached = raw.dig("prompt_tokens_details", "cached_tokens")
      usage["cached_tokens"] = cached if cached.is_a?(Integer)
      usage
    end

    def clean_list(items, limit: 6)
      Array(items).filter_map { |item| item.to_s.strip.presence }.first(limit)
    end
  end
end
