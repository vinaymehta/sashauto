# One JDSN RFQ dump of one SASH entity: downloaded by the RFQ sync (source "jdsn", RfqSyncJob) or uploaded by hand
# (source "upload"), with what it changed in the RFQ list. The file itself is kept (Deere data: only the RFQ users reach
# it, through Api::RfqsController).
class RfqDump < ApplicationRecord
  SOURCES = %w[jdsn upload].freeze

  belongs_to :uploaded_by, class_name: "User", optional: true
  has_one_attached :file

  validates :entity, inclusion: { in: Rfq::ENTITY_KEYS }
  validates :source, inclusion: { in: SOURCES }

  # The latest dump of each entity: { "india" => RfqDump, "inc" => RfqDump } (an entity with none is left out).
  def self.latest_by_entity
    where(id: group(:entity).maximum(:id).values).index_by(&:entity)
  end
end
