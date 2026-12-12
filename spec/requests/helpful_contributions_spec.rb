# frozen_string_literal: true

require "rails_helper"

# Helpful contributions: only members who switched it on are listed, zero points included; staff never.
describe HelpfulContributionsController do
  fab!(:group) { Fabricate(:group, name: "leaderboard", public_admission: true, public_exit: true) }
  fab!(:inside) { Fabricate(:user) }
  fab!(:outside) { Fabricate(:user) }
  fab!(:staff_member) { Fabricate(:moderator) }

  before do
    SiteSetting.sideloaded_apps_ranking_enabled = true
    SiteSetting.helpful_contributions_enabled = true
    SiteSetting.helpful_contributions_group = "leaderboard"
    group.add(inside)
    group.add(staff_member)
  end

  it "lists only members who switched it on, with zero points too" do
    get "/helpful-contributions.json"
    expect(response.status).to eq(200)
    names = response.parsed_body["rows"].map { |r| r["username"] }
    expect(names).to eq([inside.username])
    expect(response.parsed_body["rows"].first["points"]).to eq(0)
  end

  it "gives a point for a like on a reply in a public category, and none for a like on a whisper" do
    category = Fabricate(:category, slug: "general-discussion")
    topic = Fabricate(:topic, category: category)
    Fabricate(:post, topic: topic)
    reply = Fabricate(:post, topic: topic, user: inside)
    whisper = Fabricate(:post, topic: topic, user: inside, post_type: Post.types[:whisper])
    PostActionCreator.like(outside, reply)
    PostAction.create!(user: Fabricate(:user), post: whisper, post_action_type_id: PostActionType.types[:like])
    get "/helpful-contributions.json", params: { period: "all" }
    row = response.parsed_body["rows"].find { |r| r["username"] == inside.username }
    expect(row["likes"]).to eq(1)
    expect(row["points"]).to eq(1)
  end

  it "drops a member from the table at once when they become staff" do
    get "/helpful-contributions.json"
    expect(response.parsed_body["rows"].map { |r| r["username"] }).to include(inside.username)
    inside.update!(moderator: true)
    get "/helpful-contributions.json"
    expect(response.parsed_body["rows"].map { |r| r["username"] }).not_to include(inside.username)
  end

  it "sends the top 30 and the member's own row, not everyone" do
    others = Fabricate.times(31, :user)
    others.each { |u| group.add(u) }
    me = Fabricate(:user)
    group.add(me)
    sign_in(me)
    get "/helpful-contributions.json"
    rows = response.parsed_body["rows"]
    expect(response.parsed_body["total"]).to eq(33)
    expect(rows.size).to eq(31)
    expect(rows.last["username"]).to eq(me.username)
  end

  if defined?(DiscourseReactions::ReactionUser)
    it "gives no point for a like that came with another reaction" do
      SiteSetting.discourse_reactions_enabled = true
      category = Fabricate(:category, slug: "help")
      topic = Fabricate(:topic, category: category)
      Fabricate(:post, topic: topic)
      reply = Fabricate(:post, topic: topic, user: inside)
      clapper = Fabricate(:user)
      reaction = DiscourseReactions::Reaction.create!(post_id: reply.id, reaction_type: 0, reaction_value: "clap")
      DiscourseReactions::ReactionUser.create!(reaction_id: reaction.id, user_id: clapper.id, post_id: reply.id)
      PostAction.create!(user: clapper, post: reply, post_action_type_id: PostActionType.types[:like])
      PostActionCreator.like(outside, reply)
      get "/helpful-contributions.json", params: { period: "all" }
      row = response.parsed_body["rows"].find { |r| r["username"] == inside.username }
      expect(row["likes"]).to eq(1)
    end
  end

  it "does not show real names while names are switched off" do
    inside.update!(name: "Real Name")
    SiteSetting.enable_names = false
    get "/helpful-contributions.json"
    expect(response.parsed_body["rows"].first["name"]).to be_nil
  end

  it "shows nobody from a group whose members the visitor may not see" do
    group.update!(members_visibility_level: Group.visibility_levels[:staff])
    get "/helpful-contributions.json"
    expect(response.parsed_body["rows"]).to eq([])
  end

  it "answers nothing while the setting is off" do
    SiteSetting.helpful_contributions_enabled = false
    get "/helpful-contributions.json"
    expect(response.status).to eq(404)
  end

  it "tells a member whether they take part" do
    sign_in(outside)
    get "/helpful-contributions.json"
    expect(response.parsed_body["participating"]).to eq(false)
    sign_in(inside)
    get "/helpful-contributions.json"
    expect(response.parsed_body["participating"]).to eq(true)
  end

  # periods: this month by default, the last N months (1 to 36), all time without a comparison
  it "uses this month by default, the last N months on request, and all time without a comparison" do
    get "/helpful-contributions.json"
    expect(response.parsed_body).to include("period" => "month", "compare" => true)

    get "/helpful-contributions.json", params: { period: "months", months: 6 }
    expect(response.parsed_body).to include("period" => "months", "months" => 6)

    get "/helpful-contributions.json", params: { period: "months", months: 99 }
    expect(response.parsed_body["months"]).to eq(36)

    get "/helpful-contributions.json", params: { period: "all" }
    expect(response.parsed_body).to include("period" => "all", "compare" => false)
    expect(response.parsed_body["rows"].first["previous_points"]).to be_nil
  end
end
