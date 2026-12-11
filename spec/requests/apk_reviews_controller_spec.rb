# frozen_string_literal: true

require "rails_helper"

describe ApkReviewsController do
  before { SiteSetting.sideloaded_apps_ranking_enabled = true }

  def sideloaded_category
    @sideloaded_category ||=
      Fabricate(
        :category,
        slug: SiteSetting.sideloaded_apps_category_slug,
        name: "Sideloaded Apps Ranking",
      )
  end

  def topic_in_sideloaded
    @topic_in_sideloaded ||= Fabricate(:topic, category: sideloaded_category)
  end

  def apk_review_for_topic(topic)
    Fabricate(
      :apk_review,
      topic: topic,
      user: topic.user,
      app_name: "My App",
      app_category: "utilities",
      apk_link: "https://example.com/app.apk",
      apk_version: "1.2.3",
      author_rating: 5,
      app_description: "A useful app with at least twenty characters.",
    )
  end

  def mark_checked(topic)
    topic.custom_fields["apk_verified_by_mudita"] = "true"
    topic.custom_fields["apk_verified_at"] = Date.current.iso8601
    topic.save_custom_fields
  end

  describe "review listings" do
    let(:listed) { topic_in_sideloaded }
    let(:unlisted) { Fabricate(:topic, category: sideloaded_category, visible: false) }

    before do
      converted = Fabricate(:topic, category: sideloaded_category)
      Fabricate(:post, topic: converted, user: converted.user)
      moved = Fabricate(:topic, category: sideloaded_category)
      deleted = Fabricate(:topic, category: sideloaded_category)
      [listed, unlisted, converted, moved, deleted].each do |topic|
        apk_review_for_topic(topic)
        ApkReport.create!(topic: topic, user: topic.user)
      end
      converted.convert_to_private_message(Discourse.system_user)
      expect(converted.reload.archetype).to eq(Archetype.private_message)
      moved.update!(category: Fabricate(:category))
      deleted.trash!
    end

    it "lists only visible regular apps for anonymous visitors" do
      %w[reviews catalog top].each do |endpoint|
        get "/sideloaded-apps/#{endpoint}.json"
        expect(response.status).to eq(200)
        key = endpoint == "reviews" ? "reviews" : "apps"
        expect(response.parsed_body.fetch(key).pluck("topic_id")).to eq([listed.id])
      end
    end

    it "includes unlisted apps in the team queue and insights" do
      sign_in(Fabricate(:admin))
      get "/sideloaded-apps/queue.json"
      expect(response.status).to eq(200)
      expect(response.parsed_body.fetch("reports").pluck("app").pluck("topic_id")).to contain_exactly(listed.id, unlisted.id)
      expect(response.parsed_body.fetch("open_reports")).to eq(2)

      get "/sideloaded-apps/insights.json"
      expect(response.status).to eq(200)
      expect(response.parsed_body.fetch("most_discussed").pluck("topic_id")).to contain_exactly(listed.id, unlisted.id)
    end
  end

  describe "#index" do
    it "returns reviews without login" do
      review = apk_review_for_topic(topic_in_sideloaded)

      get "/sideloaded-apps/reviews.json"

      expect(response.status).to eq(200)
      parsed = response.parsed_body
      expect(parsed["reviews"]).to be_present
      expect(parsed["total_count"]).to be >= 1
    end
  end

  describe "#show" do
    it "returns review when it exists" do
      topic = topic_in_sideloaded
      review = apk_review_for_topic(topic)

      get "/sideloaded-apps/reviews/#{topic.id}.json"

      expect(response.status).to eq(200)
      parsed = response.parsed_body
      expect(parsed["review"]["app_name"]).to eq("My App")
      expect(parsed["review"]["apk_version"]).to eq("1.2.3")
    end

    it "returns 404 when review does not exist" do
      get "/sideloaded-apps/reviews/999999.json"

      expect(response.status).to eq(404)
    end
  end

  describe "#create" do
    it "requires topic in sideloaded category" do
      sign_in(Fabricate(:user))
      other_topic = Fabricate(:topic)

      post "/sideloaded-apps/reviews.json",
           params: {
             topic_id: other_topic.id,
             review: {
               app_name: "App",
               app_category: "utilities",
               apk_link: "https://example.com/app.apk",
               apk_version: "1.0",
               author_rating: 4,
               app_description: "Description with twenty characters.",
             },
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to include("Kompakt App Ranking category")
    end

    it "allows topic author to create review" do
      user = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: user)

      sign_in(user)

      post "/sideloaded-apps/reviews.json",
           params: {
             topic_id: topic.id,
             review: {
               app_name: "New App",
               app_category: "social",
               apk_link: "https://example.com/new.apk",
               apk_version: "2.0",
               author_rating: 5,
               app_description: "A new app description with enough characters here.",
             },
           }

      expect(response.status).to eq(201)
      parsed = response.parsed_body
      expect(parsed["review"]["app_name"]).to eq("New App")
      expect(parsed["review"]["apk_version"]).to eq("2.0")
    end

    it "allows staff to create review for others" do
      admin = Fabricate(:admin)
      user = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: user)

      sign_in(admin)

      post "/sideloaded-apps/reviews.json",
           params: {
             topic_id: topic.id,
             review: {
               app_name: "Staff App",
               app_category: "education",
               apk_link: "https://example.com/staff.apk",
               apk_version: "1.0",
               author_rating: 3,
               app_description: "Staff-created review with sufficient text length.",
             },
           }

      expect(response.status).to eq(201)
      expect(response.parsed_body["review"]["app_name"]).to eq("Staff App")
    end

    it "rejects non-author non-staff" do
      author = Fabricate(:user)
      other_user = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: author)

      sign_in(other_user)

      post "/sideloaded-apps/reviews.json",
           params: {
             topic_id: topic.id,
             review: {
               app_name: "Hijack",
               app_category: "other",
               apk_link: "https://example.com/hijack.apk",
               apk_version: "1.0",
               author_rating: 1,
               app_description: "Attempt to create review for someone else topic.",
             },
           }

      expect(response.status).to eq(403)
    end
  end

  describe "#report_outdated" do
    it "requires message of at least 20 characters" do
      topic = topic_in_sideloaded
      review = apk_review_for_topic(topic)
      reporter = Fabricate(:user)

      sign_in(reporter)

      post "/sideloaded-apps/report-outdated.json",
           params: { topic_id: topic.id, message: "Short" }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to include("20")
    end

    it "rejects reporting own review" do
      user = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: user)
      review = apk_review_for_topic(topic)

      sign_in(user)

      post "/sideloaded-apps/report-outdated.json",
           params: { topic_id: topic.id, message: "This is my own outdated report message." }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to include("cannot report your own")
    end

    it "sends report with valid message" do
      author = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: author)
      review = apk_review_for_topic(topic)
      reporter = Fabricate(:user, refresh_auto_groups: true)

      sign_in(reporter)

      post "/sideloaded-apps/report-outdated.json",
           params: {
             topic_id: topic.id,
             message: "The Play Store shows version 7.0, but this review lists 6.45.",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["success"]).to eq(true)
      expect(response.parsed_body["message_sent"]).to eq(true)
      expect(Topic.private_messages.where(user_id: reporter.id).count).to eq(1)
      expect(ApkReport.where(topic_id: topic.id, user_id: reporter.id, status: "open").count).to eq(1)
    end

    def report(topic)
      post "/sideloaded-apps/report-outdated.json",
           params: { topic_id: topic.id, message: "The Play Store shows version 7.0, but this review lists 6.45." }
    end

    it "keeps the report but sends no message when core does not let the member send messages" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic)
      reporter = Fabricate(:user, trust_level: TrustLevel[0], refresh_auto_groups: true)
      expect(Guardian.new(reporter).can_send_private_messages?).to eq(false)
      sign_in(reporter)

      report(topic)

      expect(response.status).to eq(200)
      expect(response.parsed_body["message_sent"]).to eq(false)
      expect(Topic.private_messages.where(user_id: reporter.id)).to be_empty
      expect(ApkReport.where(topic_id: topic.id, user_id: reporter.id).count).to eq(1)
    end

    it "takes one open report per member and app" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic)
      sign_in(Fabricate(:user, refresh_auto_groups: true))

      report(topic)
      report(topic)

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to include("already reported")
      expect(ApkReport.where(topic_id: topic.id).count).to eq(1)
      expect(Topic.private_messages.count).to eq(1)
    end

    it "limits reports to 5 an hour" do
      topics = 6.times.map { Fabricate(:topic, category: sideloaded_category).tap { |t| apk_review_for_topic(t) } }
      sign_in(Fabricate(:user, refresh_auto_groups: true))
      RateLimiter.enable

      topics.each { |topic| report(topic) }

      expect(response.status).to eq(429)
      expect(response.headers["Retry-After"]).to be_present
      expect(ApkReport.count).to eq(5)
    ensure
      RateLimiter.disable
    end
  end

  describe "#rate" do
    it "rejects rating own review" do
      user = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: user)
      apk_review_for_topic(topic)

      sign_in(user)

      post "/sideloaded-apps/rate.json", params: { topic_id: topic.id, rating: 5 }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to include("cannot rate your own")
    end

    it "rejects rating outside 1-5" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic)
      rater = Fabricate(:user)

      sign_in(rater)

      post "/sideloaded-apps/rate.json", params: { topic_id: topic.id, rating: 6 }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to include("1 and 5")
    end

    it "accepts valid rating" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic)
      rater = Fabricate(:user)

      sign_in(rater)

      post "/sideloaded-apps/rate.json", params: { topic_id: topic.id, rating: 4 }

      expect(response.status).to eq(200)
      parsed = response.parsed_body
      expect(parsed["success"]).to eq(true)
      expect(parsed["user_rating"]).to eq(4)
    end

    it "replaces the user's previous rating instead of adding a second one" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic)
      rater = Fabricate(:user)

      sign_in(rater)

      post "/sideloaded-apps/rate.json", params: { topic_id: topic.id, rating: 4 }
      expect(response.status).to eq(200)

      post "/sideloaded-apps/rate.json", params: { topic_id: topic.id, rating: 2 }

      expect(response.status).to eq(200)
      parsed = response.parsed_body
      expect(parsed["user_rating"]).to eq(2)
      expect(parsed["community_average"]).to eq(2.0)
      expect(parsed["community_count"]).to eq(1)
    end
  end

  describe "#update" do
    it "records an edit that leaves the version alone without bumping the topic" do
      author = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: author)
      Fabricate(:post, topic: topic, user: author)
      review = apk_review_for_topic(topic)
      bumped_at = 3.days.ago.change(usec: 0)
      topic.update_column(:bumped_at, bumped_at)

      sign_in(author)

      put "/sideloaded-apps/reviews/#{topic.id}.json",
          params: { review: { app_description: "A rewritten description, long enough." } }

      expect(response.status).to eq(200)
      expect(review.reload.app_description).to include("rewritten")
      expect(topic.reload.posts.last.raw).to include("Review updated by")
      expect(topic.bumped_at).to eq_time(bumped_at)
    end

    # Forum 2.0: a new version tells followers, so it bumps the topic
    it "bumps the topic when the version changes" do
      author = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: author)
      Fabricate(:post, topic: topic, user: author)
      review = apk_review_for_topic(topic)
      bumped_at = 3.days.ago.change(usec: 0)
      topic.update_column(:bumped_at, bumped_at)

      sign_in(author)

      put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { apk_version: "1.2.4" } }

      expect(response.status).to eq(200)
      expect(review.reload.apk_version).to eq("1.2.4")
      expect(topic.reload.posts.last.raw).to include("Review updated by")
      expect(topic.bumped_at).to be > bumped_at
    end

    it "dates a version or checksum change but not a description edit" do
      author = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: author)
      Fabricate(:post, topic: topic, user: author)
      review = apk_review_for_topic(topic)

      sign_in(author)

      put "/sideloaded-apps/reviews/#{topic.id}.json",
          params: { review: { app_description: "A rewritten description, long enough." } }
      expect(review.reload.version_updated_at).to be_nil

      freeze_time
      put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { apk_version: "2.0.0" } }
      expect(review.reload.version_updated_at).to eq_time(Time.current)

      get "/c/#{sideloaded_category.slug}/#{sideloaded_category.id}/l/latest.json"
      listed = response.parsed_body["topic_list"]["topics"].find { |t| t["id"] == topic.id }
      expect(Time.zone.parse(listed["apk_version_updated_at"])).to eq_time(Time.current)
    end
  end

  describe "#track_download" do
    it "updates last_access_date when link is accessible" do
      topic = topic_in_sideloaded
      review = apk_review_for_topic(topic)
      original_date = 3.days.ago
      review.update_column(:last_access_date, original_date)

      allow_any_instance_of(ApkReviewsController).to receive(:probe_url) do
        double("response", code: "200")
      end

      sign_in(Fabricate(:user))

      post "/sideloaded-apps/track-download.json", params: { topic_id: topic.id }

      expect(response.status).to eq(200)
      expect(response.parsed_body["success"]).to eq(true)
      expect(review.reload.last_access_date).to be > original_date
    end
  end

  describe "outbound probe rate limits" do
    before do
      allow(::DiscourseApkRanking::LinkProbe).to receive(:stream_download).and_return(double(error: "blocked", code: nil, content_type: nil, truncated: false))
      sideloaded_category
      RateLimiter.enable
    end

    after { RateLimiter.disable }

    it "limits checksums per user" do
      sign_in(Fabricate(:user, refresh_auto_groups: true))
      5.times { post "/sideloaded-apps/compute-checksum.json", params: { url: "https://example.com/app.apk" } }
      post "/sideloaded-apps/compute-checksum.json", params: { url: "https://example.com/app.apk" }

      expect(response.status).to eq(429)
      expect(response.headers["Retry-After"].to_i).to be_between(1, 600)
      expect(response.parsed_body["error_type"]).to eq("rate_limit")
    end

    it "limits checksums per IP across accounts" do
      10.times do
        sign_in(Fabricate(:user, refresh_auto_groups: true))
        post "/sideloaded-apps/compute-checksum.json", params: { url: "https://example.com/app.apk" }
      end
      sign_in(Fabricate(:user, refresh_auto_groups: true))
      post "/sideloaded-apps/compute-checksum.json", params: { url: "https://example.com/app.apk" }

      expect(response.status).to eq(429)
    end
  end

  describe "first link check of a new app" do
    after { RateLimiter.disable }

    it "stops after 10 new apps in 10 minutes and leaves the rest to the scheduled check" do
      author = Fabricate(:user)
      probe = ::DiscourseApkRanking::LinkProbe::ProbeResult.new(ok: true, code: 200, link_type: "file", error: nil)
      expect(::DiscourseApkRanking::LinkProbe).to receive(:probe).exactly(10).times.and_return(probe)
      topics =
        11.times.map do |i|
          topic = Fabricate(:topic, category: sideloaded_category, user: author)
          topic.custom_fields.merge!(
            "apk_app_name" => "App #{i}", "apk_link" => "https://example.com/#{i}.apk", "apk_version" => "1.0",
            "apk_author_rating" => "4", "apk_description" => "A useful app with at least twenty characters.",
          )
          topic.save_custom_fields
          topic
        end

      RateLimiter.enable
      topics.each { |topic| DiscourseEvent.trigger(:topic_created, topic, {}, author) }

      expect(ApkReview.where(topic_id: topics.map(&:id)).count).to eq(11)
      expect(ApkVerification.find_by(topic_id: topics.first.id).availability_status).to eq("available")
      expect(ApkVerification.find_by(topic_id: topics.last.id)).to have_attributes(availability_status: "unknown", last_checked_at: nil)
    end
  end

  describe "#compute_checksum" do
    it "allows the app author" do
      user = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: user)
      apk_review_for_topic(topic)
      sign_in(user)
      allow(::DiscourseApkRanking::LinkProbe).to receive(:stream_download).and_return(double(error: "blocked", code: nil, content_type: nil, truncated: false))

      post "/sideloaded-apps/compute-checksum.json", params: { topic_id: topic.id, url: "https://example.com/app.apk" }

      expect(response.status).to eq(200)
    end

    it "allows a member checking a new submission that has no topic yet" do
      sideloaded_category
      sign_in(Fabricate(:user, refresh_auto_groups: true))
      allow(::DiscourseApkRanking::LinkProbe).to receive(:stream_download).and_return(double(error: "blocked", code: nil, content_type: nil, truncated: false))

      post "/sideloaded-apps/compute-checksum.json", params: { url: "https://example.com/app.apk" }

      expect(response.status).to eq(200)
    end

    it "rejects a new-submission check from someone who may not post an app" do
      sideloaded_category.set_permissions(everyone: :readonly, staff: :full)
      sideloaded_category.save!
      sign_in(Fabricate(:user, refresh_auto_groups: true))
      expect(::DiscourseApkRanking::LinkProbe).not_to receive(:stream_download)

      post "/sideloaded-apps/compute-checksum.json", params: { url: "https://example.com/app.apk" }

      expect(response.status).to eq(403)
    end

    it "rejects people who do not own the app" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic)
      sign_in(Fabricate(:user))

      post "/sideloaded-apps/compute-checksum.json", params: { topic_id: topic.id, url: "https://example.com/app.apk" }

      expect(response.status).to eq(403)
    end
  end

  # Checked by Mudita and Featured are the Mudita team's marks, not every moderator's
  describe "#mark" do
    fab!(:team) { Fabricate(:group, name: "MuditaTeam") }

    it "refuses a moderator who is not in the team group" do
      sign_in(Fabricate(:moderator))
      post "/sideloaded-apps/mark.json", params: { topic_id: topic_in_sideloaded.id, mark: "featured", value: "true" }
      expect(response.status).to eq(403)
    end

    it "lets a MuditaTeam member set a mark with the default group setting" do
      apk_review_for_topic(topic_in_sideloaded)
      member = Fabricate(:user)
      team.add(member)
      sign_in(member)
      post "/sideloaded-apps/mark.json", params: { topic_id: topic_in_sideloaded.id, mark: "featured", value: "true" }
      expect(response.status).to eq(200)
      expect(TopicCustomField.exists?(topic_id: topic_in_sideloaded.id, name: "apk_featured")).to eq(true)
    end

    it "refuses a mark on an app the team member cannot see" do
      apk_review_for_topic(topic_in_sideloaded)
      topic_in_sideloaded.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
      member = Fabricate(:user)
      team.add(member)
      sign_in(member)
      post "/sideloaded-apps/mark.json", params: { topic_id: topic_in_sideloaded.id, mark: "featured", value: "true" }
      expect(response.status).to eq(404)
      expect(TopicCustomField.exists?(topic_id: topic_in_sideloaded.id, name: "apk_featured")).to eq(false)
    end

    it "sets Checked by Mudita only for the version the team member saw" do
      review = apk_review_for_topic(topic_in_sideloaded)
      member = Fabricate(:user)
      team.add(member)
      sign_in(member)
      review.update_column(:apk_version, "2.0.0") # released while the page was open

      post "/sideloaded-apps/mark.json", params: { topic_id: topic_in_sideloaded.id, mark: "verified", value: "true", version: "1.2.3" }
      expect(response.status).to eq(409)
      expect(response.parsed_body["errors"].first).to include("2.0.0")
      post "/sideloaded-apps/mark.json", params: { topic_id: topic_in_sideloaded.id, mark: "verified", value: "true" }
      expect(response.status).to eq(409)
      expect(TopicCustomField.exists?(topic_id: topic_in_sideloaded.id, name: "apk_verified_by_mudita")).to eq(false)

      post "/sideloaded-apps/mark.json", params: { topic_id: topic_in_sideloaded.id, mark: "verified", value: "true", version: "v2.0.0" }
      expect(response.status).to eq(200)
      expect(TopicCustomField.exists?(topic_id: topic_in_sideloaded.id, name: "apk_verified_by_mudita")).to eq(true)
    end

    it "refuses a mark on a topic that is not an app" do
      member = Fabricate(:user)
      team.add(member)
      sign_in(member)
      post "/sideloaded-apps/mark.json", params: { topic_id: Fabricate(:topic).id, mark: "featured", value: "true" }
      expect(response.status).to eq(404)
    end
  end

  describe "#resolve_report" do
    let(:topic) { topic_in_sideloaded }
    let(:reporter) { Fabricate(:user) }

    before { apk_review_for_topic(topic) }

    ApkReport::KINDS.each do |kind|
      it "refuses the app author's attempts to resolve or reopen a #{kind} report" do
        sign_in(topic.user)
        report = ApkReport.create!(topic: topic, user: reporter, kind: kind)
        post "/sideloaded-apps/reports/#{report.id}/resolve.json"
        expect(response.status).to eq(403)
        expect(report.reload.status).to eq("open")

        report.update!(status: "done")
        post "/sideloaded-apps/reports/#{report.id}/resolve.json", params: { reopen: "true" }
        expect(response.status).to eq(403)
        expect(report.reload.status).to eq("done")
      end
    end

    it "hides a report from a category moderator once the app is somewhere they cannot see" do
      SiteSetting.enable_category_group_moderation = true
      group = Fabricate(:group)
      Fabricate(:category_moderation_group, category: sideloaded_category, group: group)
      moderator = Fabricate(:user)
      group.add(moderator)
      report = ApkReport.create!(topic: topic, user: reporter, kind: "outdated")
      topic.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
      sign_in(moderator)

      post "/sideloaded-apps/reports/#{report.id}/resolve.json"

      expect(response.status).to eq(404)
      expect(report.reload.status).to eq("open")
    end

    it "lets the apps team resolve and reopen using boolean form values" do
      sign_in(Fabricate(:moderator))
      report = ApkReport.create!(topic: topic, user: reporter, kind: "unsafe")
      post "/sideloaded-apps/reports/#{report.id}/resolve.json", params: { reopen: "false" }
      expect(response.status).to eq(200)
      expect(report.reload.status).to eq("done")

      post "/sideloaded-apps/reports/#{report.id}/resolve.json", params: { reopen: "true" }
      expect(response.status).to eq(200)
      expect(report.reload.status).to eq("open")
    end
  end

  describe "a hard-deleted topic" do
    it "takes its reports and its version history with it, and leaves other apps alone" do
      gone = Fabricate(:topic, category: sideloaded_category)
      kept = topic_in_sideloaded
      [gone, kept].each do |topic|
        apk_review_for_topic(topic)
        ApkReport.create!(topic: topic, user: Fabricate(:user))
        ApkVersion.create!(topic_id: topic.id, user_id: topic.user_id, version: "1.0", released_at: Time.current)
      end

      gone.trash!
      expect(ApkReport.where(topic_id: gone.id).count).to eq(1) # a soft delete can be undone, the rows stay

      gone.destroy!

      expect(ApkReport.pluck(:topic_id)).to eq([kept.id])
      expect(ApkVersion.pluck(:topic_id)).to eq([kept.id])
    end
  end

  describe "category moderators" do
    fab!(:mods) { Fabricate(:group) }
    fab!(:moderator) { Fabricate(:user, refresh_auto_groups: true) }

    before do
      mods.add(moderator)
      Fabricate(:category_moderation_group, category: sideloaded_category, group: mods)
    end

    def current_user_queries
      track_sql_queries { get "/session/current.json" }.size.tap { expect(response.status).to eq(200) }
    end

    it "count as the apps team only while category group moderation is on" do
      SiteSetting.enable_category_group_moderation = true
      expect(::DiscourseApkRanking.apps_team?(moderator)).to eq(true)
      expect(::DiscourseApkRanking.apps_moderator_usernames).to eq([moderator.username])

      SiteSetting.enable_category_group_moderation = false
      expect(::DiscourseApkRanking.apps_team?(moderator)).to eq(false)
      expect(::DiscourseApkRanking.apps_moderator_usernames).to eq([])
    end

    it "sends a report to them only while category group moderation is on" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic)
      SiteSetting.enable_category_group_moderation = false
      sign_in(Fabricate(:user, refresh_auto_groups: true))

      post "/sideloaded-apps/report-outdated.json",
           params: { topic_id: topic.id, message: "The Play Store shows version 7.0, but this review lists 6.45." }

      expect(response.status).to eq(200)
      expect(Topic.private_messages.last.allowed_users).not_to include(moderator)
    end

    it "notices a moderation group added or removed at once" do
      SiteSetting.enable_category_group_moderation = true
      expect(::DiscourseApkRanking.apps_team?(moderator)).to eq(true)
      sideloaded_category.update!(moderating_group_ids: []) # the way core's category form removes them
      expect(CategoryModerationGroup.where(category_id: sideloaded_category.id)).to be_empty
      expect(::DiscourseApkRanking.apps_team?(moderator)).to eq(false)
    end

    [true, false].each do |moderation|
      it "adds no query to the current user's page data with category group moderation #{moderation ? "on" : "off"}" do
        SiteSetting.enable_category_group_moderation = moderation
        sign_in(moderator)
        current_user_queries # warm up
        with_flag = current_user_queries
        expect(response.parsed_body["current_user"]["apps_team"]).to eq(moderation)

        allow(::DiscourseApkRanking).to receive(:apps_team?).and_return(false)
        expect(current_user_queries).to eq(with_flag)
      end
    end
  end

  # the team queue lists only apps the viewer can see
  describe "#queue" do
    it "leaves out an app moved into a private category the moderator cannot see" do
      SiteSetting.enable_category_group_moderation = true
      mods = Fabricate(:group)
      moderator = Fabricate(:user)
      mods.add(moderator)
      Fabricate(:category_moderation_group, category: sideloaded_category, group: mods)
      visible = apk_review_for_topic(topic_in_sideloaded)
      hidden_topic = Fabricate(:topic, category: sideloaded_category)
      hidden = apk_review_for_topic(hidden_topic)
      [visible, hidden].each { |r| r.update_columns(updated_at: 1.year.ago) }
      hidden_topic.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
      sign_in(moderator)
      get "/sideloaded-apps/queue.json"
      expect(response.status).to eq(200)
      ids = response.parsed_body["stale"].map { |a| a["topic_id"] }
      expect(ids).to include(topic_in_sideloaded.id)
      expect(ids).not_to include(hidden_topic.id)
    end
  end

  # an edit of the download link clears Checked by Mudita; an author who cannot see the topic cannot edit it
  describe "#update" do
    before do
      allow_any_instance_of(ApkReviewsController).to receive(:probe_url) { double("response", code: "200", "[]": "") }
    end

    { apk_version: "2.0", apk_checksum: "a" * 64, apk_link: "https://example.com/other.apk" }.each do |field, value|
      it "clears both Checked by Mudita fields when only #{field} changes" do
        topic = topic_in_sideloaded
        review = apk_review_for_topic(topic)
        mark_checked(topic)
        sign_in(topic.user)

        put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { field => value, mmd_dedicated: "false" } }

        expect(response.status).to eq(200)
        expect(review.reload[field]).to eq(value)
        expect(TopicCustomField.where(topic_id: topic.id, name: %w[apk_verified_by_mudita apk_verified_at])).to be_empty
      end
    end

    it "refuses an author who can no longer see the topic" do
      review = apk_review_for_topic(topic_in_sideloaded)
      private_cat = Fabricate(:private_category, group: Fabricate(:group))
      topic_in_sideloaded.update!(category: private_cat)
      sign_in(topic_in_sideloaded.user)
      put "/sideloaded-apps/reviews/#{topic_in_sideloaded.id}.json", params: { review: { apk_version: "9.9.9" } }
      expect(response.status).to eq(404)
      expect(review.reload.apk_version).to eq("1.2.3")
    end
  end

  # a release feeds the "Updated" label and bumps the topic
  describe "#release" do
    it "dates the version, bumps the topic and leaves a developer without a rating" do
      author = Fabricate(:user)
      topic = Fabricate(:topic, category: sideloaded_category, user: author)
      Fabricate(:post, topic: topic, user: author)
      review = apk_review_for_topic(topic)
      topic.custom_fields["apk_author_is_developer"] = "true"
      topic.save_custom_fields
      mark_checked(topic)
      review.update_column(:author_rating, nil)
      bumped_at = 3.days.ago.change(usec: 0)
      topic.update_column(:bumped_at, bumped_at)
      sign_in(author)

      freeze_time
      post "/sideloaded-apps/release.json", params: { topic_id: topic.id, version: "2.0.0", changelog: "Faster start" }

      expect(response.status).to eq(200)
      review.reload
      expect(review.apk_version).to eq("2.0.0")
      expect(review.version_updated_at).to eq_time(Time.current)
      expect(review.author_rating).to be_nil
      expect(topic.reload.bumped_at).to eq_time(Time.current)
      expect(topic.posts.last.raw).to include("Version 2.0.0 is out")
      expect(ApkVersion.where(topic_id: topic.id).count).to eq(2)
      expect(TopicCustomField.where(topic_id: topic.id, name: %w[apk_verified_by_mudita apk_verified_at])).to be_empty
    end
  end

  describe "download link check" do
    let(:topic) { topic_in_sideloaded }
    let!(:review) do
      Fabricate(:post, topic: topic, user: topic.user)
      apk_review_for_topic(topic)
    end

    before do
      allow_any_instance_of(ApkReviewsController).to receive(:probe_url) { double("response", code: "200", "[]": "") }
      sign_in(topic.user)
    end

    ["notes https://example.com/a.apk", "javascript:alert(1)//https://example.com/a.apk", "https://"].each do |bad|
      it "refuses #{bad.inspect} in a release and in an edit" do
        post "/sideloaded-apps/release.json", params: { topic_id: topic.id, version: "2.0", changelog: "Faster start", apk_link: bad }
        expect(response.status).to eq(422)

        put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { apk_link: bad } }
        expect(response.status).to eq(422)

        expect(review.reload.apk_link).to eq("https://example.com/app.apk")
        expect(ApkVersion.where(topic_id: topic.id)).to be_empty
      end
    end

    it "accepts a full address" do
      post "/sideloaded-apps/release.json", params: { topic_id: topic.id, version: "2.0", changelog: "Faster start", apk_link: "https://example.com/releases/a.apk?x=1" }
      expect(response.status).to eq(200)
      expect(review.reload.apk_link).to eq("https://example.com/releases/a.apk?x=1")
    end

    it "still saves other fields of a review whose old link would not pass today" do
      review.update_column(:apk_link, "see https://example.com/a.apk")
      put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { app_description: "A rewritten description, long enough." } }
      expect(response.status).to eq(200)
    end
  end

  describe "list queries" do
    def queries_for(path)
      track_sql_queries { get path }.size.tap { expect(response.status).to eq(200) }
    end

    def add_app
      topic = Fabricate(:topic, category: sideloaded_category)
      apk_review_for_topic(topic)
      topic.custom_fields["apk_mmd_dedicated"] = "true"
      topic.save_custom_fields
      ApkVersion.create!(topic_id: topic.id, user_id: topic.user_id, version: "1.2.3", released_at: Time.current)
    end

    %w[/sideloaded-apps/catalog.json /sideloaded-apps/reviews.json].each do |path|
      it "runs the same number of queries for one app and for four on #{path}" do
        add_app
        queries_for(path) # warm up
        one = queries_for(path)
        3.times { add_app }

        expect(queries_for(path)).to eq(one)
        key = path.include?("catalog") ? "apps" : "reviews"
        expect(response.parsed_body[key].size).to eq(4)
      end
    end
  end

  describe "version history" do
    let(:topic) { topic_in_sideloaded }
    let!(:review) do
      Fabricate(:post, topic: topic, user: topic.user)
      apk_review_for_topic(topic)
    end

    def history
      get "/sideloaded-apps/reviews/#{topic.id}.json"
      response.parsed_body["review"]["versions"].map { |v| [v["version"], v["current"]] }
    end

    it "marks the version of an edit after a release as current" do
      sign_in(topic.user)
      post "/sideloaded-apps/release.json", params: { topic_id: topic.id, version: "2.0", changelog: "Faster start" }
      put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { apk_version: "2.1" } }

      expect(response.parsed_body["review"]["apk_version"]).to eq("2.1")
      expect(history).to eq([["2.1", true], ["2.0", false], ["1.2.3", false]])
    end

    it "puts the review's version on top when the history has no row for it" do
      ApkVersion.create!(topic_id: topic.id, user_id: topic.user_id, version: "2.0", released_at: 1.day.ago)
      review.update_column(:apk_version, "2.1")

      expect(history).to eq([["2.1", true], ["2.0", false]])
    end

    it "still clears Checked by Mudita when the new version is only a letter v" do
      mark_checked(topic)
      sign_in(topic.user)
      put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { apk_version: "v", apk_checksum: "b" * 64 } }

      expect(response.status).to eq(200)
      expect(review.reload.apk_checksum).to eq("b" * 64)
      expect(TopicCustomField.where(topic_id: topic.id, name: %w[apk_verified_by_mudita apk_verified_at])).to be_empty
      expect(ApkVersion.where(topic_id: topic.id)).to be_empty
    end

    it "adds no row for an edit that leaves the version alone" do
      sign_in(topic.user)
      put "/sideloaded-apps/reviews/#{topic.id}.json", params: { review: { app_description: "A rewritten description, long enough." } }

      expect(ApkVersion.where(topic_id: topic.id)).to be_empty
      expect(history).to eq([["1.2.3", true]])
    end
  end

  describe "a release under the same download link" do
    it "drops the old file's checksum and the old check result" do
      topic = topic_in_sideloaded
      Fabricate(:post, topic: topic, user: topic.user)
      review = apk_review_for_topic(topic)
      review.update_column(:apk_checksum, "a" * 64)
      ApkVerification.create!(topic_id: topic.id, availability_status: "available", consistency_status: "consistent", last_computed_checksum: "a" * 64, last_checked_at: Time.current)
      sign_in(topic.user)

      post "/sideloaded-apps/release.json", params: { topic_id: topic.id, version: "2.0.0", changelog: "Faster start" }

      expect(response.status).to eq(200)
      expect(review.reload.apk_link).to eq("https://example.com/app.apk")
      expect(review.apk_checksum).to be_nil
      expect(ApkVerification.find_by(topic_id: topic.id)).to have_attributes(consistency_status: "unknown", last_computed_checksum: nil)
    end
  end

  describe "a file swapped under the same link" do
    it "clears Checked by Mudita when the link check finds another checksum" do
      topic = topic_in_sideloaded
      review = apk_review_for_topic(topic)
      review.update_column(:apk_checksum, "a" * 64)
      mark_checked(topic)
      allow(::DiscourseApkRanking::LinkProbe).to receive(:probe).and_return(
        ::DiscourseApkRanking::LinkProbe::ProbeResult.new(ok: true, code: 200, link_type: "file", error: nil),
      )
      allow(::DiscourseApkRanking::LinkProbe).to receive(:stream_download) do |_url, **_opts, &block|
        block.call("another file")
        ::DiscourseApkRanking::LinkProbe::DownloadResult.new(code: 200, bytes_read: 12, truncated: false, error: nil)
      end

      Jobs::VerifyApkLinks.new.execute({})

      expect(ApkVerification.find_by(topic_id: topic.id).consistency_status).to eq("inconsistent")
      expect(TopicCustomField.where(topic_id: topic.id, name: %w[apk_verified_by_mudita apk_verified_at])).to be_empty
      expect(UserHistory.where(custom_type: "apk_check_cleared", topic_id: topic.id).count).to eq(1)
    end

    it "keeps the mark when the stored checksum only differs in letter case" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic).update_column(:apk_checksum, Digest::SHA256.hexdigest("the file").upcase)
      mark_checked(topic)
      allow(::DiscourseApkRanking::LinkProbe).to receive(:probe).and_return(
        ::DiscourseApkRanking::LinkProbe::ProbeResult.new(ok: true, code: 200, link_type: "file", error: nil),
      )
      allow(::DiscourseApkRanking::LinkProbe).to receive(:stream_download) do |_url, **_opts, &block|
        block.call("the file")
        ::DiscourseApkRanking::LinkProbe::DownloadResult.new(code: 200, bytes_read: 8, truncated: false, error: nil)
      end

      Jobs::VerifyApkLinks.new.execute({})

      expect(ApkVerification.find_by(topic_id: topic.id).consistency_status).to eq("consistent")
      expect(topic.reload.custom_fields["apk_verified_by_mudita"]).to eq("true")
    end

    it "keeps the mark when the file could not be downloaded" do
      topic = topic_in_sideloaded
      apk_review_for_topic(topic).update_column(:apk_checksum, "a" * 64)
      mark_checked(topic)
      allow(::DiscourseApkRanking::LinkProbe).to receive(:probe).and_return(
        ::DiscourseApkRanking::LinkProbe::ProbeResult.new(ok: true, code: 200, link_type: "file", error: nil),
      )
      allow(::DiscourseApkRanking::LinkProbe).to receive(:stream_download).and_return(
        ::DiscourseApkRanking::LinkProbe::DownloadResult.new(code: 503, bytes_read: 0, truncated: false, error: nil),
      )

      Jobs::VerifyApkLinks.new.execute({})

      expect(topic.reload.custom_fields["apk_verified_by_mudita"]).to eq("true")
    end
  end

  describe "the release announcement goes through core's post checks" do
    let(:author) { Fabricate(:user, trust_level: TrustLevel[0], refresh_auto_groups: true) }
    let(:topic) { Fabricate(:topic, category: sideloaded_category, user: author) }
    let!(:review) do
      Fabricate(:post, topic: topic, user: author)
      apk_review_for_topic(topic)
    end

    before { sign_in(author) }

    def release(changelog)
      post "/sideloaded-apps/release.json", params: { topic_id: topic.id, version: "2.0.0", changelog: changelog }
    end

    def expect_nothing_released
      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"]).to be_present
      expect(response.parsed_body["errors"].join).not_to include("Unprocessable")
      expect(review.reload.apk_version).to eq("1.2.3")
      expect(ApkVersion.where(topic_id: topic.id)).to be_empty
      expect(topic.reload.posts.count).to eq(1)
    end

    it "refuses a blocked watched word" do
      Fabricate(:watched_word, word: "casinoword", action: WatchedWord.actions[:block])
      release("Now with casinoword inside")
      expect_nothing_released
      expect(response.parsed_body["errors"].join).to include("casinoword")
    end

    it "keeps the link limit for new members" do
      SiteSetting.newuser_max_links = 2
      release((1..6).map { |i| "https://example.com/page#{i}" }.join(" "))
      expect_nothing_released
    end

    it "says why when the topic is closed, and keeps Checked by Mudita" do
      mark_checked(topic)
      topic.update!(closed: true)
      release("Faster start")
      expect_nothing_released
      expect(topic.reload.custom_fields["apk_verified_by_mudita"]).to eq("true")
    end
  end

  # one ratings calculation, the same as the apps list
  describe "#catalog" do
    it "sends the same rating the apps list shows" do
      topic = topic_in_sideloaded
      Fabricate(:post, topic: topic, user: topic.user)
      apk_review_for_topic(topic)
      PluginStore.set("sideloaded_ratings", "t#{topic.id}_u#{Fabricate(:user).id}", 4)
      PluginStore.set("sideloaded_ratings", "t#{topic.id}_u#{Fabricate(:user).id}", 5)

      get "/sideloaded-apps/catalog.json"
      app = response.parsed_body["apps"].find { |a| a["topic_id"] == topic.id }
      stats = ApkReview.community_stats_for([topic.id])[topic.id]

      expect(app["count"]).to eq(2)
      expect(app["average"]).to eq(stats[:average])
      expect(app["plain_average"]).to eq(4.5)
    end
  end
end
