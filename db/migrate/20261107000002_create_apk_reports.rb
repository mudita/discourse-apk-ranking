# frozen_string_literal: true

# Forum 2.0: reports about an app (outdated version, broken link, unsafe) kept as a list with a status,
# so moderators work through them instead of hunting private messages.
class CreateApkReports < ActiveRecord::Migration[7.0]
  def change
    create_table :apk_reports do |t|
      t.integer :topic_id, null: false
      t.integer :user_id, null: false
      t.string :kind, null: false, default: "outdated"
      t.text :note
      t.string :status, null: false, default: "open"
      t.integer :resolved_by_id
      t.datetime :resolved_at
      t.timestamps
    end
    add_index :apk_reports, %i[status created_at]
    add_index :apk_reports, :topic_id
  end
end
