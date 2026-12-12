# frozen_string_literal: true

# Forum 2.0: one plain notification (no email of its own) to everyone watching or tracking a topic and to its voters
# when the team sets a status on it. The person who set the status is left out. A newer status replaces that member's
# unread status notice for the same topic, so a status changed several times reads as one notice, not a pile.
module Jobs
  class MuditaStatusChanged < ::Jobs::Base
    def execute(args)
      topic = Topic.find_by(id: args[:topic_id])
      label = MuditaReports::STATUS[args[:tag].to_s]
      return if topic.nil? || label.nil?

      ids =
        TopicUser
          .where(topic_id: topic.id)
          .where("notification_level >= ?", TopicUser.notification_levels[:tracking])
          .pluck(:user_id)
      ids += DiscourseTopicVoting::Vote.where(topic_id: topic.id).pluck(:user_id) if defined?(DiscourseTopicVoting::Vote)
      ids = ids.uniq - [args[:actor_id]]
      data = { message: "mudita.status_changed", display_username: "Status: #{label}", topic_title: topic.title }.to_json
      Notification
        .where(user_id: ids, topic_id: topic.id, notification_type: Notification.types[:custom], read: false)
        .where("data::jsonb @> ?", { message: "mudita.status_changed" }.to_json)
        .delete_all
      User
        .where(id: ids)
        .human_users
        .find_each do |u|
          Notification.create!(
            notification_type: Notification.types[:custom],
            user_id: u.id,
            topic_id: topic.id,
            post_number: 1,
            data: data,
          )
        rescue StandardError => e
          Rails.logger.warn("mudita_status_changed: topic #{topic.id}, user #{u.id}: #{e.message}")
        end
    end
  end
end
