# frozen_string_literal: true

# Forum 2.0: a released version of an app (version, what changed, link).
class ::ApkVersion < ActiveRecord::Base
  self.table_name = "apk_versions"

  belongs_to :topic, class_name: "::Topic"
  belongs_to :user, class_name: "::User"

  validates :topic_id, :user_id, :version, :released_at, presence: true
  validates :version, length: { maximum: 50 }
  validates :changelog, length: { maximum: 5000 }

  scope :newest_first, -> { order(released_at: :desc, id: :desc) }

  def self.plain(version)
    version.to_s.strip.sub(/\A[vV]/, "")
  end

  # The history starts with the version the app had before its first recorded change.
  def self.start_history_for(review)
    return if where(topic_id: review.topic_id).exists?
    create!(topic_id: review.topic_id, user_id: review.user_id, version: plain(review.apk_version), apk_link: review.apk_link,
            apk_checksum: review.apk_checksum, released_at: review.updated_at || review.created_at)
  end
end
