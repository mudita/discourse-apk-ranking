# frozen_string_literal: true

require "rails_helper"

# Forum 2.0: setting a status tells the topic's followers, in a job, and not the person who set it.
describe Jobs::MuditaStatusChanged do
  fab!(:topic)
  fab!(:follower, :user)
  fab!(:setter, :admin)
  fab!(:bystander, :user)

  before do
    SiteSetting.sideloaded_apps_ranking_enabled = true
    TopicUser.change(follower.id, topic.id, notification_level: TopicUser.notification_levels[:watching])
    TopicUser.change(setter.id, topic.id, notification_level: TopicUser.notification_levels[:watching])
  end

  it "notifies followers once, leaving out the person who set the status and members who do not follow" do
    expect { described_class.new.execute(topic_id: topic.id, tag: "planned", actor_id: setter.id) }.to change {
      Notification.where(topic_id: topic.id).count
    }.by(1)
    note = Notification.find_by(topic_id: topic.id)
    expect(note.user_id).to eq(follower.id)
    expect(JSON.parse(note.data)["display_username"]).to eq("Status: Planned")
    expect(Notification.where(user_id: [setter.id, bystander.id]).count).to eq(0)
  end

  it "replaces an unread status notice for the same topic, and keeps one that was already read" do
    described_class.new.execute(topic_id: topic.id, tag: "planned", actor_id: setter.id)
    described_class.new.execute(topic_id: topic.id, tag: "under-consideration", actor_id: setter.id)
    notes = Notification.where(user_id: follower.id, topic_id: topic.id)
    expect(notes.count).to eq(1)
    expect(JSON.parse(notes.first.data)["display_username"]).not_to eq("Status: Planned")

    notes.update_all(read: true)
    described_class.new.execute(topic_id: topic.id, tag: "planned", actor_id: setter.id)
    expect(Notification.where(user_id: follower.id, topic_id: topic.id).count).to eq(2)
  end

  it "does nothing for a tag that is not a status" do
    expect { described_class.new.execute(topic_id: topic.id, tag: "kompakt", actor_id: setter.id) }.not_to change {
      Notification.count
    }
  end
end
