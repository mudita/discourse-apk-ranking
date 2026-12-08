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
end
