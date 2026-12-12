# frozen_string_literal: true

# Rows whose topic was hard-deleted stayed behind in the two tables (review, 11 Dec 2026). From now on the plugin
# removes them when the topic is destroyed; this removes the ones already left.
class RemoveOrphanedApkVersionsAndReports < ActiveRecord::Migration[7.0]
  def up
    execute "DELETE FROM apk_reports WHERE NOT EXISTS (SELECT 1 FROM topics WHERE topics.id = apk_reports.topic_id)"
    execute "DELETE FROM apk_versions WHERE NOT EXISTS (SELECT 1 FROM topics WHERE topics.id = apk_versions.topic_id)"
  end

  def down
    # the removed rows pointed at topics that no longer exist; nothing to bring back
  end
end
