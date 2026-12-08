# frozen_string_literal: true

# The theme's Display and Keyboard shortcuts choices reach the member's own browser
RSpec.describe "current user mf_saved" do
  fab!(:user)
  fab!(:other, :user)

  before { SiteSetting.apk_ranking_enabled = true if SiteSetting.respond_to?(:apk_ranking_enabled=) }

  it "sends the member's own saved choices and nothing else" do
    keys = UserField.create!(name: "Keyboard shortcuts", description: "x", field_type: "text", editable: true, requirement: "optional")
    devices = UserField.create!(name: "Devices", description: "x", field_type: "text", editable: true, requirement: "optional")
    user.set_user_field(keys.id, '{"keys":{"next":"n"}}')
    user.set_user_field(devices.id, "Kompakt")
    user.save_custom_fields(true)
    other.set_user_field(keys.id, '{"keys":{"next":"x"}}')
    other.save_custom_fields(true)

    sign_in(user)
    get "/session/current.json"
    saved = response.parsed_body["current_user"]["mf_saved"]
    expect(saved).to eq("Keyboard shortcuts" => '{"keys":{"next":"n"}}')
  end

  it "is empty when nothing is saved" do
    sign_in(user)
    get "/session/current.json"
    expect(response.parsed_body["current_user"]["mf_saved"]).to eq({})
  end
end
