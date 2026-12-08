# Cached one-call AI summary for one part number, shared across DTP and GMBH (Ai::PartInsightJob, Ai::PartInsight).
class PartAiInsight < ApplicationRecord
  include AiInsightRecord

  STALE_AFTER = 24.hours

  normalizes :part_number, with: ->(value) { OrderRows::Normalizer.part_number(value) }

  validates :part_number, presence: true, uniqueness: true

  # Stale when not done, older than STALE_AFTER, or generated before the latest completed order upload.
  def stale?(latest_upload_at: UploadBatch.where(status: "completed").maximum(:completed_at))
    return true unless done? && generated_at.present?
    return true if generated_at < STALE_AFTER.ago

    latest_upload_at.present? && generated_at < latest_upload_at
  end
end
