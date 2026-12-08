# frozen_string_literal: true

# Forum 2.0: one report about an app, open until a moderator or the developer marks it done.
class ::ApkReport < ActiveRecord::Base
  self.table_name = "apk_reports"
  KINDS = %w[outdated broken unsafe other].freeze

  belongs_to :topic, class_name: "::Topic"
  belongs_to :user, class_name: "::User"

  validates :topic_id, :user_id, presence: true
  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: %w[open done] }

  scope :open_first, -> { order(Arel.sql("CASE WHEN status = 'open' THEN 0 ELSE 1 END"), created_at: :desc) }
end
