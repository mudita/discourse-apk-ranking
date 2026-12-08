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
