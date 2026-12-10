# Shared lifecycle for cached single-call AI insights (DashboardAiSummary, PartAiInsight):
# status (pending → running → done / failed) and race-safe upsert helpers.
module AiInsightRecord
  extend ActiveSupport::Concern

  STATUSES = %w[pending running done failed].freeze

  included do
    validates :status, inclusion: { in: STATUSES }
  end

  class_methods do
    # Two requests at once (the panel opening twice) can both find no row: the second one's insert then fails on the
    # uniqueness validation or the unique index, so it takes the row the first one made.
    def upsert_by!(attrs)
      find_or_initialize_by(attrs).tap { |record| yield(record) }
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
      existing = find_by(attrs)
      raise e unless existing

      existing.tap { |record| yield(record) }
    end
  end

  def running!
    update!(status: "running", error: nil)
  end

  def complete!(result)
    update!(
      status: "done",
      summary: result[:summary],
      points: result[:points],
      usage: result[:usage] || {},
      provider: result[:provider],
      model: result[:model],
      error: nil,
      generated_at: Time.current
    )
  end

  def fail!(message)
    update!(status: "failed", error: message.to_s.first(1000))
  end

  def done?
    status == "done"
  end

  def running?
    status == "running"
  end

  def failed?
    status == "failed"
  end
end
