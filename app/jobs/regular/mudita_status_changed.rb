# frozen_string_literal: true

# Forum 2.0: one plain notification (no email of its own) to everyone watching or tracking a topic and to its voters
# when the team sets a status on it. The person who set the status is left out. A newer status replaces that member's
# unread status notice for the same topic, so a status changed several times reads as one notice, not a pile.
module Jobs
  class MuditaStatusChanged < ::Jobs::Base
    def execute(args)
      # the settings are read again here: a job queued before someone turned them off sends nothing
      return unless SiteSetting.sideloaded_apps_ranking_enabled && SiteSetting.mudita_status_notifications_enabled
      topic = Topic.find_by(id: args[:topic_id])
      label = MuditaReports::STATUS[args[:tag].to_s]
      return if topic.nil? || label.nil? || topic.archetype != Archetype.default
      # a job that runs late, after the status was changed again or removed, sends nothing
      return unless topic.tags.exists?(name: args[:tag].to_s)

      ids =
        TopicUser
          .where(topic_id: topic.id)
          .where("notification_level >= ?", TopicUser.notification_levels[:tracking])
          .pluck(:user_id)
      ids += DiscourseTopicVoting::Vote.where(topic_id: topic.id).pluck(:user_id) if defined?(DiscourseTopicVoting::Vote)
      # a voter who muted the topic hears nothing
      muted = TopicUser.where(topic_id: topic.id, notification_level: TopicUser.notification_levels[:muted]).pluck(:user_id)
      ids = ids.uniq - muted - [args[:actor_id]]
      data = { message: "mudita.status_changed", display_username: "Status: #{label}", topic_title: topic.title }.to_json
      User
        .where(id: ids)
        .human_users
        .find_each do |u|
          # someone who follows a topic they can no longer see (moved to a private category, made private) gets nothing
          next unless Guardian.new(u).can_see?(topic)
          # old unread notice out and new one in together: if creating fails, the member keeps the old one
          Notification.transaction do
            Notification
              .where(user_id: u.id, topic_id: topic.id, notification_type: Notification.types[:custom], read: false)
              .where("data::jsonb @> ?", { message: "mudita.status_changed" }.to_json)
              .delete_all
            Notification.create!(
              notification_type: Notification.types[:custom],
              user_id: u.id,
              topic_id: topic.id,
              post_number: 1,
              data: data,
            )
          end
        end
    end
  end
end
