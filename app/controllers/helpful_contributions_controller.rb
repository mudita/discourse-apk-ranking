# frozen_string_literal: true

# Forum 2.0, Helpful contributions: the Mudita leaderboard. Only members who switched it on in Settings
# (they join the self-join group "leaderboard") are listed, also with zero points. Points cover the chosen period (this month, the last N months or all time):
#   10 for a reply marked as the solution to another member's question
#    6 for a bug report or idea of theirs that the team confirmed (Known issue, Planned or Delivered)
#    6 for an app they built and published in Kompakt App Ranking
#    1 for each like their posts received
# in General Discussion, Help, Issues and Requests and Kompakt App Ranking. Posting more, reading, visiting and
# reactions earn nothing. Staff and the Mudita team are never listed. Points grant no level, badge or title.
class HelpfulContributionsController < ::ApplicationController
  requires_plugin "discourse-apk-ranking"

  # off unless the setting is on: the page and its data, not only the link
  before_action { raise Discourse::NotFound unless SiteSetting.helpful_contributions_enabled }

  # Periods: this calendar month (the default), the last N months (1 to 36, 3 to start with),
  # or all time. Each compares with the same span just before it, except all time.
  MAX_MONTHS = 36
  CATEGORY_SLUGS = %w[general-discussion help issues-and-requests].freeze
  STATUS_TAGS = %w[known-issue planned delivered].freeze

  def show
    respond_to do |format|
      format.html { render "default/empty" }
      format.json { render json: payload }
    end
  end

  private

  def window
    now = Time.zone.now
    case params[:period]
    when "all"
      { key: "all", from: Time.zone.at(0), to: now, compare: false }
    when "months", "quarter"
      n = params[:period] == "quarter" ? 3 : params[:months].to_i.clamp(1, MAX_MONTHS)
      from = now - n.months
      # the period before ends where this one starts: no day counted twice, none left out
      { key: "months#{n}", months: n, from: from, to: now, before: from - n.months, before_end: from, compare: true }
    else
      from = now.beginning_of_month
      # this month so far against the same days of last month, never running into this month
      before = from - 1.month
      { key: "month", from: from, to: now, before: before, before_end: [before + (now - from), from].min, compare: true }
    end
  end

  def payload
    group = Group.find_by(name: SiteSetting.helpful_contributions_group)
    w = window
    me = current_user
    mine = !!(me && group && group.group_users.exists?(user_id: me.id))
    # the Settings switch only needs to know whether this member takes part: no table work for it
    return { participating: mine, group_id: group&.id } if params[:me] == "1"
    base = { period: w[:key].sub(/\d+\z/, ""), months: w[:months], compare: w[:compare], group_id: group&.id,
             participating: mine, rows: [] }
    return base unless group
    # a group whose members this visitor may not see is not shown, whatever the setting points at
    return base unless guardian.can_see_group_members?(group)
    # the table is the same for everyone: worked out at most every ten minutes, and again as soon as someone joins
    # or leaves, joins the team, becomes staff or is suspended (one small query, not a list of every member)
    key = "helpful_contributions:#{w[:key]}:#{w[:from].to_date}:#{group.id}:#{version(group)}"
    rows = Discourse.cache.fetch(key, expires_in: 10.minutes) { table(group, w) }
    # the page shows the top 30; a member further down also gets their own row, nothing more is sent
    shown = rows.first(TOP)
    own = me && rows.drop(TOP).find { |r| r[:id] == me.id }
    base.merge(rows: own ? shown + [own] : shown, total: rows.size)
  end

  TOP = 30

  def version(group)
    team = Group.find_by(name: SiteSetting.sideloaded_apps_marks_group)
    DB.query_single(<<~SQL, group: group.id, team: team&.id || -1).join("-")
      SELECT COUNT(*), COALESCE(MAX(gu.id), 0), COALESCE((EXTRACT(EPOCH FROM MAX(u.updated_at)) * 1000000)::bigint, 0),
             (SELECT COUNT(*) || '.' || COALESCE(MAX(id), 0) FROM group_users WHERE group_id = :team)
      FROM group_users gu JOIN users u ON u.id = gu.user_id
      WHERE gu.group_id = :group
    SQL
  end

  def table(group, w)
    now = w[:to]
    from = w[:from]

    users = User.real.activated.not_suspended.where(id: group.group_users.select(:user_id)).where(admin: false, moderator: false)
    team = Group.find_by(name: SiteSetting.sideloaded_apps_marks_group)
    users = users.where.not(id: team.group_users.select(:user_id)) if team
    users = users.includes(:primary_group).to_a
    return [] if users.empty?

    ids = users.map(&:id)
    now_counts = counts(ids, from, now)
    # the period before covers the same length of time: this month so far against the same number of days last
    # month, not the whole of it
    old_counts = w[:compare] ? counts(ids, w[:before], w[:before_end]) : Hash.new { |h, k| h[k] = { solved: 0, likes: 0, recognised: 0 } }
    joined = group.group_users.where(user_id: ids).pluck(:user_id, :created_at).to_h

    rows = users.map do |u|
      c = now_counts[u.id]
      prev = old_counts[u.id]
      {
        id: u.id,
        username: u.username,
        name: SiteSetting.enable_names ? u.name : nil,
        avatar_template: u.avatar_template,
        title: u.title,
        trust_level: u.trust_level,
        solved: c[:solved],
        likes: c[:likes],
        recognised: c[:recognised],
        points: points(c),
        previous_points: w[:compare] ? points(prev) : nil,
        new_here: w[:compare] && joined[u.id] && joined[u.id] > from,
      }
    end
    rows.sort_by! { |r| [-r[:points], -r[:solved], r[:id]] }
    rank = 0
    last = nil
    rows.each_with_index do |r, i|
      rank += 1 if r[:points] != last
      last = r[:points]
      r[:rank] = rank
    end
    rows
  end

  def points(c)
    c[:solved] * 10 + c[:recognised] * 6 + c[:likes]
  end

  # only public categories: a private subcategory such as the Developer corner must never add points that hint at
  # what happens there
  def category_ids
    @category_ids ||= begin
      # the apps category follows the plugin's setting, like the rest of the plugin
      slugs = CATEGORY_SLUGS + [SiteSetting.sideloaded_apps_category_slug]
      top = Category.where(slug: slugs, parent_category_id: nil, read_restricted: false).pluck(:id)
      (top + Category.where(parent_category_id: top, read_restricted: false).pluck(:id)).uniq
    end
  end

  def issues_category_id
    @issues_category_id ||= Category.find_by(slug: "issues-and-requests", read_restricted: false)&.id
  end

  # with Discourse Reactions, any reaction not excluded from likes also creates a like; only the heart counts here,
  # as the rules say, so a like that comes with another reaction from the same member is left out
  def reaction_like_filter
    return "" unless defined?(DiscourseReactions::ReactionUser) && SiteSetting.respond_to?(:discourse_reactions_enabled) &&
      SiteSetting.discourse_reactions_enabled
    main = ActiveRecord::Base.connection.quote(DiscourseReactions::Reaction.main_reaction_id)
    <<~SQL
      AND NOT EXISTS (
        SELECT 1 FROM discourse_reactions_reaction_users ru
        JOIN discourse_reactions_reactions r ON r.id = ru.reaction_id
        WHERE ru.post_id = pa.post_id AND ru.user_id = pa.user_id AND r.reaction_value <> #{main})
    SQL
  end

  def counts(ids, from, to)
    out = Hash.new { |h, k| h[k] = { solved: 0, likes: 0, recognised: 0 } }
    cats = category_ids
    return out if cats.empty?
    bind = { ids: ids, from: from, to: to, cats: cats }

    DB.query(<<~SQL, **bind).each { |r| out[r.user_id][:solved] = r.n }
      SELECT p.user_id, COUNT(DISTINCT st.topic_id) AS n
      FROM discourse_solved_topic_answers ta
      JOIN discourse_solved_solved_topics st ON st.id = ta.solved_topic_id
      JOIN posts p ON p.id = ta.answer_post_id AND p.deleted_at IS NULL AND NOT p.hidden AND p.post_type = #{Post.types[:regular]}
      JOIN topics t ON t.id = st.topic_id AND t.deleted_at IS NULL AND t.visible AND t.archetype = 'regular'
      WHERE p.user_id IN (:ids) AND p.user_id <> t.user_id
        AND t.category_id IN (:cats) AND ta.created_at >= :from AND ta.created_at < :to
      GROUP BY p.user_id
    SQL

    DB.query(<<~SQL, **bind).each { |r| out[r.user_id][:likes] = r.n }
      SELECT p.user_id, COUNT(*) AS n
      FROM post_actions pa
      JOIN posts p ON p.id = pa.post_id AND p.deleted_at IS NULL AND NOT p.hidden AND p.post_type = #{Post.types[:regular]}
      JOIN topics t ON t.id = p.topic_id AND t.deleted_at IS NULL AND t.visible AND t.archetype = 'regular'
      WHERE pa.post_action_type_id = #{PostActionType.types[:like]} AND pa.deleted_at IS NULL
        AND pa.user_id <> p.user_id AND p.user_id IN (:ids) AND t.category_id IN (:cats)
        AND pa.created_at >= :from AND pa.created_at < :to
        #{reaction_like_filter}
      GROUP BY p.user_id
    SQL

    # a bug report or idea of theirs in Issues and Requests that the team confirmed in the period
    if issues_category_id
      DB.query(<<~SQL, **bind.merge(tags: STATUS_TAGS, issues: issues_category_id)).each { |r| out[r.user_id][:recognised] += r.n }
        SELECT t.user_id, COUNT(DISTINCT t.id) AS n
        FROM topics t
        JOIN topic_tags tt ON tt.topic_id = t.id
        JOIN tags g ON g.id = tt.tag_id AND g.name IN (:tags)
        WHERE t.user_id IN (:ids) AND t.deleted_at IS NULL AND t.visible AND t.category_id = :issues
          AND tt.created_at >= :from AND tt.created_at < :to
          AND EXISTS (SELECT 1 FROM topic_tags k JOIN tags kn ON kn.id = k.tag_id
                      WHERE k.topic_id = t.id AND kn.name IN ('bug', 'feature-request'))
        GROUP BY t.user_id
      SQL
    end

    # only apps in public categories, like everything else here
    if defined?(ApkReview)
      DB.query(<<~SQL, **bind).each { |r| out[r.user_id][:recognised] += r.n }
        SELECT r.user_id, COUNT(DISTINCT r.topic_id) AS n
        FROM apk_reviews r
        JOIN topics t ON t.id = r.topic_id AND t.deleted_at IS NULL AND t.visible
        JOIN topic_custom_fields f ON f.topic_id = t.id AND f.name = 'apk_author_is_developer' AND f.value = 'true'
        WHERE r.user_id IN (:ids) AND r.created_at >= :from AND r.created_at < :to
          AND t.category_id IN (:cats)
        GROUP BY r.user_id
      SQL
    end
    out
  end
end
