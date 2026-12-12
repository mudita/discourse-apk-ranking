# frozen_string_literal: true

require "rails_helper"

# private profile numbers stay with the member and staff
describe "private profile numbers", type: :request do
  # trust level 2, so core's hide_new_user_profiles does not hide the whole profile and the checks mean something
  fab!(:owner) { Fabricate(:user, trust_level: 2) }

  before do
    SiteSetting.sideloaded_apps_ranking_enabled = true
    SiteSetting.mudita_private_profile_numbers_enabled = true
  end

  it "leaves read time and profile views out for another member" do
    sign_in(Fabricate(:user))
    get "/u/#{owner.username}.json"
    expect(response.parsed_body["user"].keys).not_to include("time_read", "profile_view_count", "last_seen_at")
    get "/u/#{owner.username}/summary.json"
    expect(response.status).to eq(200)
    summary = response.parsed_body.fetch("user_summary")
    expect(summary.keys).to include("likes_received")
    expect(summary.keys).not_to include("time_read", "days_visited", "posts_read_count")
  end

  it "hides last seen in a group's member list too" do
    group = Fabricate(:group, members_visibility_level: Group.visibility_levels[:public])
    group.add(owner)
    owner.update!(last_seen_at: 1.hour.ago)
    sign_in(Fabricate(:user))
    get "/groups/#{group.name}/members.json"
    expect(response.status).to eq(200)
    row = response.parsed_body["members"].find { |m| m["id"] == owner.id }
    expect(row.keys).not_to include("last_seen_at")
  end

  it "leaves core alone while the setting is off" do
    SiteSetting.mudita_private_profile_numbers_enabled = false
    sign_in(Fabricate(:user))
    get "/u/#{owner.username}.json"
    expect(response.parsed_body["user"].keys).to include("profile_view_count")
  end

  it "shows them to the member and to staff" do
    sign_in(owner)
    get "/u/#{owner.username}.json"
    expect(response.parsed_body["user"].keys).to include("time_read", "profile_view_count")
    sign_in(Fabricate(:admin))
    get "/u/#{owner.username}/summary.json"
    expect(response.parsed_body["user_summary"].keys).to include("time_read", "days_visited")
  end
end
