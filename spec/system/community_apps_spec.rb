# frozen_string_literal: true

describe "Community Apps", type: :system do
  fab!(:category) { Fabricate(:category, slug: "sideloaded-apps-ranking") }
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }

  before do
    SiteSetting.sideloaded_apps_ranking_enabled = true
    SiteSetting.sideloaded_apps_category_slug = category.slug
  end

  INKAPPS_URL = "https://inkapps.mudita.com/apps/2530da8b-3b4a-4bbe-bd1c-52f21f4116d3"

  def app_topic(name, app_category: "utilities", ratings: [])
    topic = Fabricate(:topic, category: category, title: "#{name} review by tester")
    Fabricate(:post, topic: topic, user: topic.user)
    Fabricate(:apk_review, topic: topic, app_name: name, app_category: app_category)
    ratings.each_with_index do |rating, i|
      PluginStore.set("sideloaded_ratings", "t#{topic.id}_u#{900_000 + i}", rating)
    end
    topic
  end

  def listed_ids_of(topics)
    ids = topics.map(&:id)
    all("tr.topic-list-item")
      .map { |row| row["data-topic-id"].to_i }
      .select { |id| ids.include?(id) }
  end

  def row(topic)
    "tr.topic-list-item[data-topic-id='#{topic.id}']"
  end

  it "keeps pinned topics first and ranks by the displayed rating, then by count" do
    pinned =
      Fabricate(
        :topic,
        category: category,
        title: "Read this before posting an app",
        pinned_at: 1.day.ago,
      )
    single_vote = app_topic("Single Vote", ratings: [5])
    # 19 x 5 + 1 x 4 averages 4.95, weighted against the catalog it shows 4.9
    katapult = app_topic("Katapult", ratings: [4] + [5] * 19)
    lower = app_topic("Average App", ratings: [4, 4])

    visit("/c/#{category.slug}/#{category.id}/l/latest?order=community_rating")

    expect(page).to have_css(row(lower))
    expect(listed_ids_of([pinned, single_vote, katapult, lower])).to eq(
      [pinned.id, katapult.id, single_vote.id, lower.id],
    )
    expect(page).to have_css("#{row(katapult)} .sideloaded-community-stars", text: "4.9")
    expect(page).to have_css("#{row(katapult)} .sideloaded-community-count", text: "(20)")
  end

  it "shows no rating for info posts even when a rating was stored for them" do
    faq = Fabricate(:topic, category: category, title: "Frequently asked questions about apps")
    Fabricate(:post, topic: faq, user: faq.user)
    PluginStore.set("sideloaded_ratings", "t#{faq.id}_u#{user.id}", 5)

    visit("/c/#{category.slug}/#{category.id}")

    expect(page).to have_css("#{row(faq)} .sideloaded-no-rating", text: "-")
  end

  it "filters the list with the Tools category pill" do
    flashlight = app_topic("Flashlight", app_category: "tools")
    calculator = app_topic("Calculator", app_category: "utilities")

    visit("/c/#{category.slug}/#{category.id}")
    expect(page).to have_css(row(calculator))

    find(".sideloaded-category-filter__pill", text: "Tools").click

    expect(page).to have_css(row(flashlight))
    expect(page).to have_no_css(row(calculator))
  end

  it "links apps marked as available in InkApps from the title cell" do
    marked = app_topic("Marked App")
    marked.custom_fields["apk_inkapps_url"] = INKAPPS_URL
    marked.save_custom_fields
    plain = app_topic("Plain App")

    visit("/c/#{category.slug}/#{category.id}")

    expect(page).to have_css(
      "#{row(marked)} a.sideloaded-inkapps-badge[href='#{INKAPPS_URL}']",
    )
    expect(page).to have_no_css("#{row(plain)} .sideloaded-inkapps-badge")
  end

  it "lets Mudita staff mark an app from its review and keeps the field from members" do
    app = app_topic("Staff Marked App")
    sign_in(user)
    visit(app.relative_url)
    expect(page).to have_css(".sideloaded-review-display")
    expect(page).to have_no_css(".sideloaded-inkapps-editor")

    sign_in(Fabricate(:admin))
    visit(app.relative_url)
    find(".sideloaded-inkapps-editor input").fill_in(with: INKAPPS_URL)
    find(".sideloaded-inkapps-editor__save").click

    expect(page).to have_css(
      ".sideloaded-review-display__header a.sideloaded-inkapps-badge[href='#{INKAPPS_URL}']",
    )
    expect(app.reload.custom_fields["apk_inkapps_url"]).to eq(INKAPPS_URL)

    find(".sideloaded-inkapps-editor__remove").click

    expect(page).to have_no_css(".sideloaded-review-display__header .sideloaded-inkapps-badge")
    expect(app.reload.custom_fields["apk_inkapps_url"]).to be_nil
  end

  it "labels recently updated apps until the label window passes" do
    SiteSetting.sideloaded_apps_updated_badge_days = 14
    fresh = app_topic("Fresh Release")
    stale = app_topic("Old Release")
    ApkReview.find_by(topic_id: fresh.id).update!(version_updated_at: 2.days.ago)
    ApkReview.find_by(topic_id: stale.id).update!(version_updated_at: 30.days.ago)

    visit("/c/#{category.slug}/#{category.id}")

    expect(page).to have_css("#{row(fresh)} .sideloaded-updated-badge", text: "Updated")
    expect(page).to have_css(row(stale))
    expect(page).to have_no_css("#{row(stale)} .sideloaded-updated-badge")
  end

  it "asks the developer for no rating in the submission form" do
    sign_in(user)

    visit("/c/#{category.slug}/#{category.id}")
    find("#create-topic").click

    expect(page).to have_css(".sideloaded-composer-fields .sideloaded-star-rating")

    find(".sideloaded-form__field--checkbox label", text: "I am the developer").click

    expect(page).to have_css(".sideloaded-form__help--developer")
    expect(page).to have_no_css(".sideloaded-composer-fields .sideloaded-star-rating")
  end

  it "shows no author rating on a developer's review" do
    dev_app = app_topic("Dev App")
    dev_app.custom_fields["apk_author_is_developer"] = "true"
    dev_app.save_custom_fields
    ApkReview.find_by(topic_id: dev_app.id).update_column(:author_rating, nil)
    other_app = app_topic("Other App")

    visit(other_app.relative_url)
    expect(page).to have_css(".sideloaded-review-display", text: /author's rating/i)

    visit(dev_app.relative_url)
    expect(page).to have_css(".sideloaded-review-display")
    expect(page).to have_no_content(/author's rating/i)
  end

  it "lets a member comment on a review without rating it" do
    app = app_topic("Commented App")
    sign_in(user)

    visit(app.relative_url)
    PageObjects::Pages::Topic.new.click_reply_button
    expect(page).to have_css(".sideloaded-reply-rating")

    composer = PageObjects::Components::Composer.new
    composer.fill_content("Works fine on my Kompakt, no stars from me yet.")
    find(".d-editor-input").send_keys(%i[control enter])

    expect(page).to have_css(".topic-post", text: "Works fine on my Kompakt")
    expect(PluginStore.get("sideloaded_ratings", "t#{app.id}_u#{user.id}")).to be_nil
  end

  it "offers Tools in the app submission form" do
    sign_in(user)

    visit("/c/#{category.slug}/#{category.id}")
    find("#create-topic").click

    expect(page).to have_css(
      "#sl-composer-app-category option[value='tools']",
      text: "Tools",
      visible: :all,
    )
  end
end
