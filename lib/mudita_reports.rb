# frozen_string_literal: true
# Forum 2.0 reports for the Mudita team on the admin dashboard (Admin, Reports).
# Six table reports: what is waiting for a reply, how Help is doing, Issues by status, which devices people have,
# the most used subject tags, and the Community Apps catalogue.
module MuditaReports
  STATUS = { "under-consideration" => "Under consideration", "planned" => "Planned", "known-issue" => "Known issue", "delivered" => "Delivered", "not-planned" => "Not planned" }.freeze
  DEVICES = { "kompakt" => "Kompakt", "pure" => "Pure", "alarm-clocks" => "Alarm clocks", "watches" => "Watches", "center" => "Mudita Center" }.freeze
  SUBJECT_GROUP = "Subject"

  def self.t(key) = I18n.t("reports.#{key}")

  # Topics members can see: regular (not private messages), listed, in a public category, so the Developer corner,
  # the team pages and unlisted topics are not counted. Deleted topics are already out.
  def self.public_topics
    Topic.joins(:category).where(archetype: "regular", visible: true, categories: { read_restricted: false })
  end

  # a real first reply: a regular post from someone other than the asker (not a team whisper, not a system note)
  REPLIED_SQL = <<~SQL
    EXISTS (SELECT 1 FROM posts r WHERE r.topic_id = topics.id AND r.post_number > 1 AND r.deleted_at IS NULL
              AND r.post_type = 1 AND r.user_id <> topics.user_id)
  SQL

  def self.register
    Report.add_report("mudita_waiting_first_reply") do |report|
      next unless SiteSetting.sideloaded_apps_ranking_enabled
      report.modes = [Report::MODES[:table]]
      report.dates_filtering = true
      report.labels = [
        { type: :topic, properties: { title: :title, id: :topic_id }, title: MuditaReports.t("mudita_waiting_first_reply.labels.topic") },
        { type: :text, property: :category, title: MuditaReports.t("mudita_waiting_first_reply.labels.category") },
        { type: :number, property: :hours, title: MuditaReports.t("mudita_waiting_first_reply.labels.hours") },
      ]
      report.data = MuditaReports.public_topics.where(closed: false).where.not(MuditaReports::REPLIED_SQL)
        .where("topics.user_id > 0").where(created_at: report.start_date..report.end_date)
        .where.not(categories: { slug: ["announcements", "saved-replies", SiteSetting.sideloaded_apps_category_slug] })
        .includes(:category).order(:created_at).limit(50)
        .map { |tp| { topic_id: tp.id, title: tp.title, category: tp.category.name, hours: ((Time.zone.now - tp.created_at) / 3600).round } }
    end

    Report.add_report("mudita_help_health") do |report|
      next unless SiteSetting.sideloaded_apps_ranking_enabled
      report.modes = [Report::MODES[:table]]
      report.dates_filtering = true
      report.labels = %i[topics replied solved solved_percent me_too].map { |k| { type: :number, property: k, title: MuditaReports.t("mudita_help_health.labels.#{k}") } }
      help = Category.find_by(slug: "help")
      ids = help ? MuditaReports.public_topics.where(category_id: help.id, created_at: report.start_date..report.end_date).pluck(:id) : []
      solved = defined?(DiscourseSolved::SolvedTopic) ? DiscourseSolved::SolvedTopic.where(topic_id: ids).count : 0
      me_too = defined?(DiscourseSolved::SharedIssue) ? DiscourseSolved::SharedIssue.where(topic_id: ids).count : 0
      replied = Topic.where(id: ids).where(MuditaReports::REPLIED_SQL).count
      report.data = [{ topics: ids.size, replied: replied, solved: solved, solved_percent: ids.empty? ? 0 : (100.0 * solved / ids.size).round, me_too: me_too }]
    end

    Report.add_report("mudita_issues_by_status") do |report|
      next unless SiteSetting.sideloaded_apps_ranking_enabled
      report.modes = [Report::MODES[:table]]
      # today's state, not a date range
      report.dates_filtering = false
      report.labels = [
        { type: :text, property: :status, title: MuditaReports.t("mudita_issues_by_status.labels.status") },
        { type: :number, property: :topics, title: MuditaReports.t("mudita_issues_by_status.labels.topics") },
        { type: :number, property: :votes, title: MuditaReports.t("mudita_issues_by_status.labels.votes") },
      ]
      issues = Category.find_by(slug: "issues-and-requests")
      report.data = STATUS.map do |tag, name|
        # only Issues and requests, where the statuses belong
        tids = issues ? MuditaReports.public_topics.where(category_id: issues.id).joins(:tags).where(tags: { name: tag }).pluck(:id) : []
        votes = defined?(DiscourseTopicVoting::TopicVoteCount) ? DiscourseTopicVoting::TopicVoteCount.where(topic_id: tids).sum(:votes_count) : 0
        { status: name, topics: tids.size, votes: votes }
      end
    end

    Report.add_report("mudita_devices") do |report|
      next unless SiteSetting.sideloaded_apps_ranking_enabled
      report.modes = [Report::MODES[:table]]
      report.dates_filtering = false
      report.labels = [
        { type: :text, property: :device, title: MuditaReports.t("mudita_devices.labels.device") },
        { type: :number, property: :following, title: MuditaReports.t("mudita_devices.labels.following") },
        { type: :number, property: :own, title: MuditaReports.t("mudita_devices.labels.own") },
        { type: :number, property: :topics, title: MuditaReports.t("mudita_devices.labels.topics") },
      ]
      field = UserField.find_by(name: "Devices")
      # the My devices field stores one row per device a member picked; alarm clocks are Harmony and Bell together
      own_names = { "kompakt" => %w[Kompakt], "pure" => %w[Pure], "alarm-clocks" => %w[Harmony Bell], "watches" => %w[Watch], "center" => ["Mudita Center"] }
      report.data = DEVICES.map do |tag, name|
        tg = Tag.find_by(name: tag)
        following = tg ? TagUser.where(tag_id: tg.id).where("notification_level > 1").count : 0
        own = field ? UserCustomField.where(name: "user_field_#{field.id}", value: own_names[tag]).distinct.count(:user_id) : 0
        # counted from listed topics in public categories, like the other reports (the tag's own count includes unlisted ones)
        topics = tg ? MuditaReports.public_topics.joins(:topic_tags).where(topic_tags: { tag_id: tg.id }).count : 0
        { device: name, following: following, own: own, topics: topics }
      end
    end

    Report.add_report("mudita_top_subjects") do |report|
      next unless SiteSetting.sideloaded_apps_ranking_enabled
      report.modes = [Report::MODES[:table]]
      report.dates_filtering = true
      report.labels = [
        { type: :text, property: :tag, title: MuditaReports.t("mudita_top_subjects.labels.tag") },
        { type: :number, property: :topics, title: MuditaReports.t("mudita_top_subjects.labels.topics") },
      ]
      group = TagGroup.find_by(name: SUBJECT_GROUP)
      names = group ? group.tags.pluck(:name) : []
      report.data = MuditaReports.public_topics.joins(:tags).where(tags: { name: names }, created_at: report.start_date..report.end_date)
        .group("tags.name").order("count_all DESC").limit(15).count.map { |tag, n| { tag: tag, topics: n } }
    end

    Report.add_report("mudita_apps") do |report|
      next unless SiteSetting.sideloaded_apps_ranking_enabled
      report.modes = [Report::MODES[:table]]
      report.dates_filtering = true
      report.labels = %i[apps new_apps reviews_rated open_reports checked featured].map { |k| { type: :number, property: k, title: MuditaReports.t("mudita_apps.labels.#{k}") } }
      cat = Category.find_by(slug: SiteSetting.sideloaded_apps_category_slug)
      # only listed app topics members can see; ratings come from the one ratings query the apps list uses, so
      # this number matches the counts shown there
      tids = cat ? MuditaReports.public_topics.where(category_id: cat.id).pluck(:id) : []
      cf = ->(name) { TopicCustomField.where(topic_id: tids, name: name, value: "true").count }
      rated = ApkReview.community_stats_for(tids).values.sum { |x| x[:count] }
      report.data = [{
        apps: ApkReview.where(topic_id: tids).count,
        new_apps: ApkReview.where(topic_id: tids, created_at: report.start_date..report.end_date).count,
        reviews_rated: rated,
        open_reports: ApkReport.where(status: "open", kind: "outdated", topic_id: tids).count,
        checked: cf.("apk_verified_by_mudita"),
        featured: cf.("apk_featured"),
      }]
    end
  end
end
