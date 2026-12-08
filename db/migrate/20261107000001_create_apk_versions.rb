# frozen_string_literal: true

# Forum 2.0: one row per released version, so an app page shows what changed and the topic
# is not filled with an audit post per edit.
class CreateApkVersions < ActiveRecord::Migration[7.0]
  def change
    create_table :apk_versions do |t|
      t.integer :topic_id, null: false
      t.integer :user_id, null: false
      t.string :version, null: false
      t.text :changelog
      t.string :apk_link
      t.string :apk_checksum
      t.datetime :released_at, null: false
      t.timestamps
    end
    add_index :apk_versions, %i[topic_id released_at]
  end
end
