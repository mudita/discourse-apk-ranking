# frozen_string_literal: true

require "digest"

class ::ApkReviewsController < ::ApplicationController
  requires_plugin "discourse-apk-ranking"

  before_action :ensure_logged_in, except: %i[index show catalog top]
  before_action :ensure_checksum_access, only: :compute_checksum
  before_action :rate_limit_outbound_probe, only: %i[compute_checksum track_download validate_link verify_now update release]

  def index
    page = params[:page].to_i
    per_page = 20

    # only apps whose topic this person may see: not deleted, listed, and not in a private category
    visible = app_reviews(guardian, listed: true)
    reviews = visible.includes(:topic, :user).offset(page * per_page).limit(per_page).to_a
    # one query each for the topic fields, the ratings and the histories of the whole page, not one per app
    # (review, 11 Dec 2026)
    preload_topic_fields(reviews)
    ids = reviews.map(&:topic_id)
    ratings = community_ratings(ids)
    versions = ApkVersion.where(topic_id: ids).newest_first.group_by(&:topic_id)

    render json: {
      reviews: reviews.map { |r| ApkReviewSerializer.new(r, root: false, ratings: ratings, versions: versions).as_json },
      total_count: visible.count,
    }
  end

  # Forum 2.0: every app in one response, for the Community Apps catalogue (list, search, sort and filters run in the browser).
  def catalog
    reviews = app_reviews(guardian, listed: true).includes(:user, :topic).to_a
    preload_topic_fields(reviews)
    ids = reviews.map(&:topic_id)
    ratings = community_ratings(ids)
    checks = ApkVerification.where(topic_id: ids).index_by(&:topic_id)
    apps = reviews.map do |r|
      t = r.topic
      cf = t.custom_fields
      v = checks[r.topic_id]
      rating = ratings[r.topic_id]
      {
        topic_id: r.topic_id,
        url: t.relative_url,
        name: r.app_name,
        category: r.app_category,
        version: r.apk_version.to_s.sub(/\A[vV]/, ""),
        username: r.user&.username,
        author_rating: r.author_rating,
        average: rating[:average],
        plain_average: rating[:plain_average],
        count: rating[:count],
        excerpt: r.app_description.to_s.gsub(/\s+/, " ").strip[0, 180],
        icon_url: cf["apk_icon_url"].presence,
        developer: cf["apk_author_is_developer"] == "true",
        made_for_kompakt: cf["apk_mmd_dedicated"] == "true",
        verified: cf["apk_verified_by_mudita"] == "true",
        verified_at: cf["apk_verified_at"].presence,
        featured: cf["apk_featured"] == "true",
        link_status: v ? v.availability_status : "unknown",
        checked_at: v&.last_checked_at,
        replies: [t.posts_count - 1, 0].max,
        views: t.views,
        created_at: r.created_at,
        updated_at: r.updated_at,
        version_updated_at: r.version_updated_at, # the "Updated" label date, for pages that draw their own list
        last_posted_at: t.last_posted_at,
      }
    end
    render json: { apps: apps, categories: ApkReview.app_categories, total: apps.size }
  end

  # Forum 2.0: the developer (or staff) releases a new version in one step: version, what changed, optional new link.
  # Updates the review, keeps the history, and adds one short reply so followers are told. No audit post.
  # A new version bumps the topic: followers should see that something changed. The release also stamps
  # version_updated_at for the "Updated" label. The author rating is never touched here, so a
  # developer's review stays without one.
  def release
    review = ApkReview.find_by(topic_id: params[:topic_id])
    return render json: { error: I18n.t("sideloaded_apps.errors.not_found") }, status: 404 unless review && review.topic && guardian.can_see?(review.topic)
    unless current_user.id == review.user_id || current_user.staff?
      return render json: { error: I18n.t("sideloaded_apps.release.only_author") }, status: 403
    end
    version = params[:version].to_s.strip.sub(/\A[vV]/, "")
    changelog = params[:changelog].to_s.strip
    link = params[:apk_link].to_s.strip.presence || review.apk_link
    return render json: { errors: [I18n.t("sideloaded_apps.release.version_required")] }, status: 422 if version.blank?
    return render json: { errors: [I18n.t("sideloaded_apps.release.changelog_required")] }, status: 422 if changelog.length < 3
    unless ApkReview.download_link?(link)
      return render json: { errors: [I18n.t("sideloaded_apps.release.link_invalid")] }, status: 422
    end
    link_changed = link != review.apk_link
    # one release is one change: version history, the review, the cleared check and the announcement are written
    # together or not at all. A release is a new file even under the same link, so the old checksum never
    # carries over and the last link check no longer says "consistent" (review, 11 Dec 2026)
    post_errors = nil
    ActiveRecord::Base.transaction do
      ApkVersion.start_history_for(review)
      ApkVersion.create!(topic_id: review.topic_id, user_id: current_user.id, version: version, changelog: changelog, apk_link: link, released_at: Time.current)
      cols = { apk_version: version, apk_link: link, updated_at: Time.current, version_updated_at: Time.current }
      cols[:apk_checksum] = nil if review.has_attribute?(:apk_checksum)
      review.update_columns(cols)
      ApkVerification.where(topic_id: review.topic_id).update_all(
        consistency_status: "unknown", consistency_description: "No checksum available", last_computed_checksum: nil,
      )
      # Forum 2.0: "Checked by Mudita" describes one version, so a new version clears it until the team checks again,
      # and the change is written to the staff action log
      clear_mudita_check(review.topic, "Version #{version}")
      # The announcement is the author's own text in public, so it goes through core's checks like any reply:
      # watched words, link limits for new members, rate limits, closed or archived topics, slow mode, silenced
      # accounts. When core refuses it, nothing of the release is kept and the member reads core's reason
      # (review, 11 Dec 2026).
      creator = PostCreator.new(current_user, topic_id: review.topic_id, raw: I18n.t("sideloaded_apps.release.announcement", version: version, changelog: changelog).strip)
      creator.create
      if creator.errors.present?
        post_errors = creator.errors.full_messages
        raise ActiveRecord::Rollback
      end
    end
    return render json: { errors: post_errors }, status: 422 if post_errors
    refresh_verification_after_edit(review) if link_changed
    render json: { review: ApkReviewSerializer.new(review.reload, root: false).as_json }
  end

  # ── Forum 2.0: the team's queue for Community Apps ──
  # Everything that needs a moderator, in one place: apps waiting for approval, open reports,
  # broken links, apps nobody has updated for six months, and possible duplicates.
  def queue
    raise Discourse::InvalidAccess unless ::DiscourseApkRanking.apps_team?(current_user)
    category = Category.find_by(slug: SiteSetting.sideloaded_apps_category_slug)
    pending = category ? ReviewableQueuedPost.pending.where(category_id: category.id).count : 0
    # only apps this person can see: an app moved into a private category stays out
    reviews = app_reviews(guardian).includes(:topic, :user).to_a
    by_topic = reviews.index_by(&:topic_id)
    app = ->(r) { r && { topic_id: r.topic_id, name: r.app_name, url: r.topic.relative_url, username: r.user&.username, version: r.apk_version.to_s.sub(/\A[vV]/, "") } }
    reports = ApkReport.includes(:user).where(topic_id: by_topic.keys).open_first.limit(50).map do |rep|
      { id: rep.id, kind: rep.kind, note: rep.note, status: rep.status, created_at: rep.created_at, reporter: rep.user&.username, app: app.call(by_topic[rep.topic_id]) }
    end
    broken = ApkVerification.where(topic_id: by_topic.keys, availability_status: "unavailable").map { |v| app.call(by_topic[v.topic_id]).merge(checked_at: v.last_checked_at) }
    stale = reviews.select { |r| r.updated_at < 6.months.ago }.sort_by(&:updated_at).first(30).map { |r| app.call(r).merge(updated_at: r.updated_at) }
    groups = reviews.group_by { |r| r.app_name.to_s.downcase.gsub(/[^a-z0-9]/, "") }.select { |k, v| k.present? && v.size > 1 }
    duplicates = groups.values.map { |v| v.map { |r| app.call(r) } }
    render json: {
      pending: pending,
      review_url: category ? "/review?category_id=#{category.id}&status=pending" : "/review",
      reports: reports,
      open_reports: ApkReport.where(topic_id: by_topic.keys, status: "open").count,
      broken: broken,
      stale: stale,
      duplicates: duplicates,
    }
  end

  def resolve_report
    raise Discourse::InvalidAccess unless ::DiscourseApkRanking.apps_team?(current_user)
    rep = ApkReport.find(params[:id])
    # a report on an app this person can no longer see does not exist for them (review, 11 Dec 2026)
    raise Discourse::NotFound unless rep.topic && guardian.can_see?(rep.topic)
    reopen = ActiveModel::Type::Boolean.new.cast(params[:reopen])
    rep.update!(status: reopen ? "open" : "done", resolved_by_id: current_user.id, resolved_at: Time.current)
    render json: { success: true, status: rep.status }
  end

  # Forum 2.0: numbers for Mudita's product team, without counting by hand.
  def insights
    raise Discourse::InvalidAccess unless ::DiscourseApkRanking.apps_team?(current_user)
    reviews = app_reviews(guardian).includes(:topic, :user).to_a
    ratings = community_ratings(reviews.map(&:topic_id))
    cf = TopicCustomField.where(topic_id: reviews.map(&:topic_id), name: %w[apk_mmd_dedicated apk_author_is_developer]).pluck(:topic_id, :name, :value).group_by(&:first)
    flag = ->(r, n) { (cf[r.topic_id] || []).any? { |_, name, v| name == n && v == "true" } }
    row = ->(r) { { topic_id: r.topic_id, name: r.app_name, url: r.topic.relative_url, username: r.user&.username, average: ratings[r.topic_id][:average], plain_average: ratings[r.topic_id][:plain_average], count: ratings[r.topic_id][:count], replies: [r.topic.posts_count - 1, 0].max, updated_at: r.updated_at } }
    months = (0..11).map { |i| i.months.ago.beginning_of_month }.reverse
    render json: {
      totals: {
        apps: reviews.size,
        developers: reviews.select { |r| flag.call(r, "apk_author_is_developer") }.map(&:user_id).uniq.size,
        ratings: ratings.values.sum { |x| x[:count] },
        updated_90_days: reviews.count { |r| r.updated_at > 90.days.ago },
      },
      by_category: reviews.group_by(&:app_category).map { |k, v|
        rated = v.select { |r| ratings[r.topic_id][:count] > 0 } # an app nobody rated is not a zero
        { category: k, apps: v.size, rated: rated.size, average: rated.any? ? (rated.sum { |r| ratings[r.topic_id][:average] } / rated.size).round(1) : nil }
      }.sort_by { |x| -x[:apps] },
      new_by_month: months.map { |m| { month: m.strftime("%b %Y"), apps: reviews.count { |r| r.created_at >= m && r.created_at < m.next_month } } },
      most_discussed: reviews.sort_by { |r| -r.topic.posts_count }.first(8).map(&row),
      # InkApps candidates: well rated by enough people, made for the Kompakt, and still maintained. The 4.5 bar is
      # on the plain average: the weighted score pulls every app towards the catalogue average, so few would pass it.
      inkapps_candidates: reviews.select { |r| ratings[r.topic_id][:count] >= 5 && ratings[r.topic_id][:plain_average] >= 4.5 && flag.call(r, "apk_mmd_dedicated") && r.updated_at > 120.days.ago }
                                 .sort_by { |r| [-ratings[r.topic_id][:average], -ratings[r.topic_id][:count]] }.first(12).map(&row),
    }
  end

  # The team's marks on an app: checked by the Mudita team, featured on the Kompakt App Ranking page.
  def mark
    raise Discourse::InvalidAccess unless ::DiscourseApkRanking.marks_allowed?(current_user)
    topic = Topic.find_by(id: params[:topic_id])
    review = topic && ApkReview.find_by(topic_id: topic.id)
    # only on an app page in Kompakt App Ranking, never on an unrelated topic, and only on an app this person
    # can see, as in the other actions (review, 11 Dec 2026)
    raise Discourse::NotFound unless review && guardian.can_see?(topic)
    field = { "verified" => "apk_verified_by_mudita", "featured" => "apk_featured" }[params[:mark].to_s] or raise Discourse::InvalidParameters
    value = params[:value].to_s == "true"
    # "Checked by Mudita" is about one version: the page says which version the team member was looking at, and a
    # page left open while the developer released a newer one must not mark that newer one
    if field == "apk_verified_by_mudita" && value && ApkVersion.plain(params[:version]) != ApkVersion.plain(review.apk_version)
      return render_json_error(I18n.t("sideloaded_apps.errors.version_changed", version: ApkVersion.plain(review.apk_version)), status: 409)
    end
    TopicCustomField.where(topic_id: topic.id, name: field).delete_all
    TopicCustomField.create!(topic_id: topic.id, name: field, value: "true") if value
    # Forum 2.0: remember when the team checked the app, so members see "Checked by Mudita" with the date
    if field == "apk_verified_by_mudita"
      TopicCustomField.where(topic_id: topic.id, name: "apk_verified_at").delete_all
      TopicCustomField.create!(topic_id: topic.id, name: "apk_verified_at", value: Date.current.iso8601) if value
    end
    # Forum 2.0: every mark change goes to the staff action log (who, which app, which version)
    StaffActionLogger.new(current_user).log_custom("apk_mark_#{params[:mark]}", topic_id: topic.id, details: "#{value ? 'set' : 'removed'} on #{review.app_name} #{review.apk_version}")
    render json: { success: true, mark: params[:mark], value: value }
  end

  # /sideloaded-apps/top: the top five by community rating, in the same order as the apps list sorted by rating:
  # weighted score first, then the number of ratings.
  def top
    # only apps this person may see, as in index and catalog
    reviews = app_reviews(guardian, listed: true).to_a
    ratings = community_ratings(reviews.map(&:topic_id))
    best = reviews.sort_by { |r| [-ratings[r.topic_id][:average], -ratings[r.topic_id][:count]] }.first(5)
    render json: { apps: best.map { |r| { topic_id: r.topic_id, name: r.app_name, average: ratings[r.topic_id][:average], plain_average: ratings[r.topic_id][:plain_average], count: ratings[r.topic_id][:count] } } }
  end

  def show
    review = ApkReview.find_by(topic_id: params[:id])

    if review && review.topic && guardian.can_see?(review.topic)
      render json: { review: ApkReviewSerializer.new(review, root: false).as_json }
    else
      render json: { error: "Review not found" }, status: 404
    end
  end

  def create
    topic = Topic.find_by(id: params[:topic_id])

    # a topic this person cannot see does not exist for them
    unless topic && guardian.can_see?(topic)
      return render json: { error: "Topic not found" }, status: 404
    end

    unless topic.category&.slug == SiteSetting.sideloaded_apps_category_slug
      return render json: { error: "Topic must be in the Kompakt App Ranking category" }, status: 422
    end

    unless current_user.id == topic.user_id || current_user.staff?
      return render json: { error: "You can only create a review for your own topic" }, status: 403
    end

    if ApkReview.exists?(topic_id: topic.id)
      return render json: { error: "A review already exists for this topic. Use PUT to update." }, status: 422
    end

    review = ApkReview.new(review_params)
    review.topic_id = topic.id
    review.user_id = current_user.id
    review.last_access_date = Time.current
    review.author_rating = nil if review.author_is_developer?

    if review.save
      render json: { review: ApkReviewSerializer.new(review, root: false).as_json }, status: 201
    else
      render json: { errors: review.errors.full_messages }, status: 422
    end
  end

  def update
    review = ApkReview.find_by(topic_id: params[:id])

    unless review
      return render json: { error: "Review not found" }, status: 404
    end

    # an author who cannot see the topic (it moved somewhere private) cannot change it either
    return render json: { error: "Review not found" }, status: 404 unless review.topic && guardian.can_see?(review.topic)

    unless current_user.id == review.user_id || current_user.staff?
      return render json: { error: "You can only update your own review" }, status: 403
    end

    old_attrs = review.attributes.slice(
      "apk_version", "apk_link", "app_description", "known_issues",
      "author_rating", "apk_checksum",
    )

    icon_url_param = params.dig(:review, :icon_url)
    mmd_dedicated_param = params.dig(:review, :mmd_dedicated)

    attrs = review_params
    attrs = attrs.except(:author_rating) if review.author_is_developer?
    # a version changed in the edit form goes into the history too, so the history and the download button
    # name the same current version (review, 11 Dec 2026); the first row is written before the review changes
    new_version_number = ApkVersion.plain(attrs[:apk_version]).present? && ApkVersion.plain(attrs[:apk_version]) != ApkVersion.plain(review.apk_version)
    ApkVersion.start_history_for(review) if new_version_number

    if review.update(attrs)
      if new_version_number
        ApkVersion.create!(topic_id: review.topic_id, user_id: current_user.id, version: ApkVersion.plain(review.apk_version),
                           apk_link: review.apk_link, apk_checksum: review.apk_checksum, released_at: Time.current)
      end
      # a new version or file: dated for the "Updated" label, and it bumps the topic so followers see it. Any other
      # edit does not bump the topic.
      new_version = review.saved_change_to_apk_version? || review.saved_change_to_apk_checksum?
      review.update_column(:version_updated_at, Time.current) if new_version
      # a new version or download through the edit form clears "Checked by Mudita" too, as a release does, and the old
      # file's checksum goes with the old link
      link_changed = old_attrs["apk_link"] != review.apk_link
      if link_changed || new_version
        if link_changed && review.has_attribute?(:apk_checksum) && review.apk_checksum == old_attrs["apk_checksum"]
          review.update_column(:apk_checksum, nil)
        end
        clear_mudita_check(review.topic, "Edited version or download")
      end
      update_topic_icon_url(review.topic, icon_url_param)
      update_topic_mmd_dedicated(review.topic, mmd_dedicated_param)
      create_edit_audit_post(review, old_attrs, bump: new_version)
      protect_screenshot_uploads(review)

      # When APK link changes, re-verify and update the verification record
      verification_data = nil
      if old_attrs["apk_link"] != review.apk_link
        verification_data = refresh_verification_after_edit(review)
      end

      response = { review: ApkReviewSerializer.new(review.reload, root: false).as_json }
      response[:verification] = verification_data if verification_data
      render json: response
    else
      render json: { errors: review.errors.full_messages }, status: 422
    end
  end

  def track_download
    review = ApkReview.find_by(topic_id: params[:topic_id])
    return render json: { error: "Review not found" }, status: 404 unless review && review.topic && guardian.can_see?(review.topic)
    return render json: { error: "No APK link" }, status: 422 if review.apk_link.blank?

    uri = URI.parse(review.apk_link)
    response = probe_url(uri, open_timeout: 5, read_timeout: 5)

    if response.code.to_i.between?(200, 299)
      review.update_column(:last_access_date, Time.current)
      render json: {
        success: true,
        last_access_date: review.last_access_date,
        apk_link: review.apk_link,
      }
    else
      render json: {
        success: false,
        error: "File not accessible (HTTP #{response.code})",
        apk_link: review.apk_link,
      }
    end
  rescue StandardError => e
    render json: {
      success: false,
      error: "Could not reach the file: #{e.message}",
      apk_link: review&.apk_link,
    }
  end

  def validate_link
    url = params[:url].to_s.strip
    return render json: { valid: false, reason: I18n.t("js.sideloaded_apps.link_validation.url_required") }, status: 422 if url.blank?

    uri = URI.parse(url)
    return render json: { valid: false, reason: I18n.t("js.sideloaded_apps.link_validation.invalid_scheme") }, status: 422 unless %w[http https].include?(uri.scheme)

    response = probe_url(uri, open_timeout: 10, read_timeout: 10)

    content_type = response["content-type"].to_s.downcase
    content_disposition = response["content-disposition"].to_s.downcase
    file_size = response["content-length"].to_i

    is_html = content_type.include?("text/html")
    is_download =
      content_disposition.include?("attachment") || content_type.include?("application/") ||
        content_type.include?("binary") || url.match?(/\.apk\z/i)

    if !response.code.to_i.between?(200, 299)
      render json: {
               valid: false,
               is_direct_download: false,
               content_type: content_type,
               file_size: file_size,
               reason: I18n.t("js.sideloaded_apps.link_validation.http_error", code: response.code),
             }
    elsif is_html && !is_download
      render json: {
               valid: true,
               is_direct_download: false,
               content_type: content_type,
               file_size: file_size,
             }
    else
      render json: { valid: true, is_direct_download: true, content_type: content_type, file_size: file_size }
    end
  rescue URI::InvalidURIError
    render json: { valid: false, reason: I18n.t("js.sideloaded_apps.link_validation.invalid_url") }
  rescue StandardError => e
    render json: { valid: false, reason: I18n.t("js.sideloaded_apps.link_validation.unreachable", message: e.message) }
  end

  MAX_DOWNLOAD_SIZE = 200.megabytes
  DOWNLOAD_TIMEOUT = 60

  def compute_checksum
    url = params[:url].to_s.strip
    return render json: { error: I18n.t("js.sideloaded_apps.link_validation.url_required") }, status: 422 if url.blank?

    uri = URI.parse(url)
    unless %w[http https].include?(uri.scheme)
      return render json: { error: I18n.t("js.sideloaded_apps.link_validation.invalid_scheme") }, status: 422
    end

    sha256 = Digest::SHA256.new
    result =
      ::DiscourseApkRanking::LinkProbe.stream_download(
        url, max_size: MAX_DOWNLOAD_SIZE, read_timeout: DOWNLOAD_TIMEOUT,
      ) do |chunk|
        sha256.update(chunk)
      end

    if result.error
      return render json: { valid_download: false, reason: I18n.t("js.sideloaded_apps.link_validation.unreachable", message: result.error) }
    end

    unless result.code&.between?(200, 299)
      return render json: { valid_download: false, reason: I18n.t("js.sideloaded_apps.link_validation.http_error", code: result.code) }
    end

    if result.content_type.to_s.include?("text/html")
      return render json: { valid_download: false, reason: I18n.t("js.sideloaded_apps.link_validation.not_a_download") }
    end

    if result.truncated
      return render json: { valid_download: false, reason: I18n.t("js.sideloaded_apps.link_validation.file_too_large", max_mb: MAX_DOWNLOAD_SIZE / 1.megabyte) }
    end

    computed = sha256.hexdigest
    user_checksum = params[:user_checksum].to_s.strip.downcase
    user_checksum_match = computed == user_checksum if user_checksum.present?

    render json: {
             valid_download: true,
             checksum: computed,
             file_size: result.bytes_read,
             user_checksum_match: user_checksum_match,
           }
  rescue URI::InvalidURIError
    render json: { valid_download: false, reason: I18n.t("js.sideloaded_apps.link_validation.invalid_url") }
  rescue StandardError => e
    render json: { valid_download: false, reason: I18n.t("js.sideloaded_apps.link_validation.unreachable", message: e.message) }
  end

  def rate
    topic = Topic.find_by(id: params[:topic_id])
    return render json: { error: "Topic not found" }, status: 404 unless topic && guardian.can_see?(topic)
    return render json: { error: "Not in sideloaded apps category" }, status: 422 unless topic.category&.slug == SiteSetting.sideloaded_apps_category_slug

    unless ApkReview.exists?(topic_id: topic.id)
      return render json: { error: "You can only rate app reviews" }, status: 422
    end

    if topic.user_id == current_user.id
      return render json: { error: "You cannot rate your own review" }, status: 422
    end

    rating = params[:rating].to_i
    return render json: { error: "Rating must be between 1 and 5" }, status: 422 unless rating.between?(1, 5)

    PluginStore.set("sideloaded_ratings", "t#{topic.id}_u#{current_user.id}", rating)

    community = ApkReview.community_rating_for(topic.id)
    render json: {
      success: true,
      user_rating: rating,
      community_average: community[:average],
      community_count: community[:count],
    }
  end

  def verify_now
    review = ApkReview.find_by(topic_id: params[:topic_id])
    return render json: { error: "Review not found" }, status: 404 unless review && review.topic && guardian.can_see?(review.topic)
    return render json: { error: "No link to verify" }, status: 422 if review.apk_link.blank?

    uri = URI.parse(review.apk_link)
    response = probe_url(uri)
    code = response.code.to_i

    content_type = response["content-type"].to_s.downcase
    is_html = content_type.include?("text/html")
    is_download = response["content-disposition"].to_s.downcase.include?("attachment") ||
      content_type.include?("application/") ||
      content_type.include?("binary") ||
      review.apk_link.match?(/\.apk\z/i)

    verification = ApkVerification.find_or_initialize_by(topic_id: review.topic_id)
    verification.link_type = (is_html && !is_download) ? "webpage" : "file"

    if code.between?(200, 299)
      verification.availability_status = "available"
      verification.availability_description = "Link is accessible (HTTP #{code})"
      review.update_column(:last_access_date, Time.current)
    else
      verification.availability_status = "unavailable"
      verification.availability_description = "Link returned HTTP #{code}"
    end
    verification.last_http_status = code

    if verification.link_type == "webpage"
      verification.consistency_status = "unknown"
      verification.consistency_description = "Webpage link: no checksum to compare"
      verification.last_computed_checksum = nil
    elsif verification.availability_status == "available" && review.apk_checksum.present?
      checksum_result = compute_checksum_for(review.apk_link, review.apk_checksum)
      # another file under the same link is not the file the team checked
      clear_mudita_check(review.topic, "The file under the download link changed") if ::DiscourseApkRanking.file_changed?(checksum_result)
      verification.consistency_status = checksum_result[:status]
      verification.consistency_description = checksum_result[:description]
      verification.last_computed_checksum = checksum_result[:checksum]
    elsif review.apk_checksum.blank?
      verification.consistency_status = "unknown"
      verification.consistency_description = "No checksum available"
    else
      verification.consistency_status = "unknown"
      verification.consistency_description = "Cannot check: the link is unavailable"
    end

    verification.last_checked_at = Time.current
    verification.save!

    render json: {
      success: true,
      verification: {
        availability_status: verification.availability_status,
        consistency_status: verification.consistency_status,
        last_checked_at: verification.last_checked_at,
        availability_description: verification.availability_description,
        consistency_description: verification.consistency_description,
        link_type: verification.link_type,
      },
      last_access_date: review.reload.last_access_date,
    }
  rescue StandardError => e
    render json: { error: "Verification failed: #{e.message}" }
  end

  def report_outdated
    review = ApkReview.find_by(topic_id: params[:topic_id])
    return render json: { error: I18n.t("sideloaded_apps.errors.not_found") }, status: 404 unless review && review.topic && guardian.can_see?(review.topic)
    return render json: { error: I18n.t("sideloaded_apps.errors.not_in_category") }, status: 422 unless review.topic&.category&.slug == SiteSetting.sideloaded_apps_category_slug
    return render json: { error: I18n.t("sideloaded_apps.report_outdated.cannot_report_own") }, status: 422 if review.user_id == current_user.id

    user_note = params[:message].to_s.strip
    if user_note.length < 20
      return render json: { error: I18n.t("sideloaded_apps.report_outdated.min_length", count: 20) }, status: 422
    end

    topic = review.topic
    author = topic.user
    topic_url = "#{Discourse.base_url}#{topic.relative_url}"
    reporter = current_user.username
    app_name = review.app_name
    version = review.apk_version

    raw = I18n.t(
      "sideloaded_apps.report_outdated.pm_body",
      reporter: reporter,
      app_name: app_name,
      version: version,
      topic_url: topic_url,
    )
    raw += "\n\n> #{user_note}" if user_note.present?

    usernames = [author.username]
    usernames += Group[:moderators].human_users.pluck(:username) if Group[:moderators]
    # Forum 2.0: the Community Apps moderators get it too
    usernames += ::DiscourseApkRanking.apps_moderator_usernames
    usernames = usernames.uniq - [current_user.username]

    return render json: { error: I18n.t("sideloaded_apps.report_outdated.no_recipients") }, status: 422 if usernames.empty?

    # One open report per member and app, and 5 reports an hour (review, 11 Dec 2026)
    if ApkReport.exists?(topic_id: review.topic_id, user_id: current_user.id, status: "open")
      return render json: { error: I18n.t("sideloaded_apps.report_outdated.already_reported") }, status: 422
    end
    RateLimiter.new(current_user, "apk_report", 5, 1.hour).performed!

    # Forum 2.0: the report is kept as a list item with a status, for the team's queue
    ApkReport.create!(topic_id: review.topic_id, user_id: current_user.id, kind: "outdated", note: user_note)

    # The message to the author and the moderators is the reporter's own private message, so core decides
    # whether this member may send it (trust level, daily limits, watched words). When core says no, the
    # report still stands in the queue and no message goes out.
    message_sent =
      begin
        creator =
          PostCreator.new(
            current_user,
            title: I18n.t("sideloaded_apps.report_outdated.pm_title", app_name: app_name),
            raw: raw,
            archetype: Archetype.private_message,
            target_usernames: usernames.join(","),
          )
        creator.create
        creator.errors.blank?
      rescue RateLimiter::LimitExceeded
        false
      end

    render json: { success: true, message_sent: message_sent }
  end

  def update_inkapps
    review = ApkReview.find_by(topic_id: params[:topic_id])
    raise Discourse::NotFound unless review&.topic
    raise Discourse::InvalidAccess unless ApkReview.inkapps_editor?(current_user)

    url = params[:url].to_s.strip.presence
    if url && !ApkReview::INKAPPS_APP_URL.match?(url)
      return(
        render json: { error: I18n.t("sideloaded_apps.errors.inkapps_invalid_url") }, status: 422
      )
    end

    topic = review.topic
    topic.custom_fields["apk_inkapps_url"] = url
    topic.save_custom_fields(true)
    StaffActionLogger.new(current_user).log_custom(
      "sideloaded_apps_inkapps",
      topic_id: topic.id,
      app_name: review.app_name,
      inkapps_url: url.to_s,
    )

    render json: { inkapps_url: url }
  end

  private

  def app_reviews(guardian, listed: false)
    category = ::DiscourseApkRanking.apps_category
    return ApkReview.none unless category

    topics = Topic.secured(guardian).where(category_id: category.id, archetype: Archetype.default, deleted_at: nil)
    topics = topics.where(visible: true) if listed
    ApkReview.where(topic_id: topics.select(:id))
  end

  # the topic custom fields the lists read, loaded for all apps in one query
  LIST_TOPIC_FIELDS = %w[apk_icon_url apk_inkapps_url apk_author_is_developer apk_mmd_dedicated apk_verified_by_mudita apk_verified_at apk_featured].freeze

  def preload_topic_fields(reviews)
    Topic.preload_custom_fields(reviews.filter_map(&:topic), LIST_TOPIC_FIELDS)
  end

  def clear_mudita_check(topic, reason)
    ::DiscourseApkRanking.clear_mudita_check(topic, reason, current_user)
  end

  # One ratings calculation for every endpoint: the query the apps list shows and sorts by.
  # :average is the weighted score, :plain_average the plain mean; an app nobody rated gets zeros.
  NO_RATINGS = { average: 0.0, plain_average: 0.0, count: 0 }.freeze

  def community_ratings(topic_ids)
    Hash.new(NO_RATINGS).merge!(ApkReview.community_stats_for(topic_ids))
  end

  # For an existing app only its author, the Kompakt App Ranking team or staff may. A new submission has no topic
  # yet, so the form cannot name one: there the gate is whether this person may post an app at all, and the
  # checksum limit below (5 per 10 minutes) bounds the downloads (review, 11 Dec 2026).
  def ensure_checksum_access
    if params[:topic_id].blank?
      category = ::DiscourseApkRanking.apps_category
      return if category && guardian.can_create_topic_on_category?(category)
      return render json: { error: I18n.t("sideloaded_apps.checksum.only_posters") }, status: :forbidden
    end
    review = ApkReview.find_by(topic_id: params[:topic_id])
    unless review && (review.user_id == current_user.id || current_user.staff? || ::DiscourseApkRanking.apps_team?(current_user))
      render json: { error: I18n.t("sideloaded_apps.checksum.only_app_people") }, status: :forbidden
    end
  end

  # requests per 10 minutes, per user and (doubled) per IP; the checksum downloads a whole APK, so it is the tightest.
  # Over the limit core answers: 429 with Retry-After and its own message (review, 11 Dec 2026).
  PROBE_LIMITS = { "compute_checksum" => 5, "validate_link" => 30, "track_download" => 60, "verify_now" => 20, "update" => 20, "release" => 20 }.freeze

  def rate_limit_outbound_probe
    max = PROBE_LIMITS.fetch(action_name, 20)
    RateLimiter.new(current_user, "apk_probe_#{action_name}", max, 10.minutes).performed!
    RateLimiter.new(nil, "apk_probe_#{action_name}_ip_#{request.remote_ip}", max * 2, 10.minutes).performed!
  end

  def compute_checksum_for(url, original_checksum)
    sha256 = Digest::SHA256.new
    max_size = SiteSetting.sideloaded_apps_max_apk_file_size_mb.megabytes

    result =
      ::DiscourseApkRanking::LinkProbe.stream_download(url, max_size: max_size) do |chunk|
        sha256.update(chunk)
      end

    if result.error
      return { status: "inconsistent", description: "Verification error: #{result.error}", checksum: nil }
    end

    unless result.code&.between?(200, 299)
      return { status: "inconsistent", description: "Could not download file (HTTP #{result.code})", checksum: nil }
    end

    if result.truncated
      return { status: "inconsistent", description: "File exceeds maximum size limit", checksum: nil }
    end

    computed = sha256.hexdigest
    if computed == original_checksum.to_s.strip.downcase
      { status: "consistent", description: "Checksum matches (SHA-256: #{computed[0..11]}...)", checksum: computed }
    else
      { status: "inconsistent", description: "Checksum differs: the file may have changed", checksum: computed }
    end
  rescue => e
    { status: "inconsistent", description: "Verification error: #{e.message}", checksum: nil }
  end

  # Backward-compatible facade over LinkProbe so callers can keep
  # passing a URI and reading `.code` / `[header]` off the result.
  # Follows redirects (essential for GitHub release downloads etc.).
  def probe_url(uri, open_timeout: 10, read_timeout: 10)
    result =
      ::DiscourseApkRanking::LinkProbe.probe(
        uri.to_s, open_timeout: open_timeout, read_timeout: read_timeout,
      )
    raise StandardError, result.error if result.error
    ProbeResponseShim.new(result)
  end

  # Wraps a LinkProbe::ProbeResult to mimic the subset of the
  # Net::HTTPResponse API that pre-existing call sites use.
  class ProbeResponseShim
    def initialize(result)
      @result = result
    end

    def code
      @result.code.to_s
    end

    def [](header)
      case header.to_s.downcase
      when "content-type" then @result.content_type
      when "content-disposition" then @result.content_disposition
      when "content-length" then @result.content_length.to_s
      when "location" then @result.final_url
      end
    end
  end

  def refresh_verification_after_edit(review)
    uri = URI.parse(review.apk_link)
    response = probe_url(uri, open_timeout: 5, read_timeout: 5)
    code = response.code.to_i

    content_type = response["content-type"].to_s.downcase
    is_html = content_type.include?("text/html")
    is_download = response["content-disposition"].to_s.downcase.include?("attachment") ||
      content_type.include?("application/") ||
      content_type.include?("binary") ||
      review.apk_link.match?(/\.apk\z/i)

    verification = ApkVerification.find_or_initialize_by(topic_id: review.topic_id)
    verification.link_type = (is_html && !is_download) ? "webpage" : "file"

    if code.between?(200, 299)
      verification.availability_status = "available"
      verification.availability_description = "Link is accessible (HTTP #{code})"
      review.update_column(:last_access_date, Time.current)
    else
      verification.availability_status = "unavailable"
      verification.availability_description = "Link returned HTTP #{code}"
    end
    verification.last_http_status = code

    if verification.link_type == "webpage"
      verification.consistency_status = "unknown"
      verification.consistency_description = "Webpage link: no checksum to compare"
      verification.last_computed_checksum = nil
    elsif verification.availability_status == "available" && review.apk_checksum.present?
      checksum_result = compute_checksum_for(review.apk_link, review.apk_checksum)
      # another file under the same link is not the file the team checked
      clear_mudita_check(review.topic, "The file under the download link changed") if ::DiscourseApkRanking.file_changed?(checksum_result)
      verification.consistency_status = checksum_result[:status]
      verification.consistency_description = checksum_result[:description]
      verification.last_computed_checksum = checksum_result[:checksum]
    elsif review.apk_checksum.blank?
      verification.consistency_status = "unknown"
      verification.consistency_description = "No checksum available"
    else
      verification.consistency_status = "unknown"
      verification.consistency_description = "Cannot check: the link is unavailable"
    end

    verification.last_checked_at = Time.current
    verification.save!

    {
      availability_status: verification.availability_status,
      consistency_status: verification.consistency_status,
      last_checked_at: verification.last_checked_at,
      availability_description: verification.availability_description,
      consistency_description: verification.consistency_description,
      link_type: verification.link_type,
    }
  rescue => e
    Rails.logger.warn("[Sideloaded Apps] Verification after edit failed for topic #{review.topic_id}: #{e.message}")
    nil
  end

  def protect_screenshot_uploads(review)
    post = Post.find_by(topic_id: review.topic_id, post_number: 1)
    ::DiscourseApkRanking.protect_screenshot_uploads_for(
      urls: review.screenshot_urls,
      target: post,
    )
  end

  FIELD_LABELS = {
    "apk_version" => "Version",
    "apk_link" => "APK Link",
    "app_description" => "Description",
    "known_issues" => "Known Issues",
    "author_rating" => "Author Rating",
    "apk_checksum" => "Checksum",
  }.freeze

  def create_edit_audit_post(review, old_attrs, bump: false)
    changes = []
    FIELD_LABELS.each do |field, label|
      old_val = old_attrs[field].to_s
      new_val = review.send(field).to_s
      next if old_val == new_val

      if field == "app_description" || field == "known_issues"
        changes << "- **#{label}** updated"
      else
        changes << "- **#{label}**: `#{old_val}` → `#{new_val}`"
      end
    end

    return if changes.empty?

    audit_body = "> **Review updated by @#{current_user.username}**\n>\n"
    audit_body += changes.map { |c| "> #{c}" }.join("\n")
    audit_body += "\n>\n> [View current review](#post_1)"

    canonical = "#{::DiscourseApkRanking::AUDIT_START}\n#{audit_body}\n#{::DiscourseApkRanking::AUDIT_END}"
    raw = "#{canonical}\n"

    post =
      PostCreator.create!(
        current_user,
        topic_id: review.topic_id,
        raw: raw,
        skip_validations: true,
        no_bump: !bump,
      )

    post.custom_fields["apk_audit_raw"] = canonical
    post.save_custom_fields
  rescue => e
    Rails.logger.error("[Sideloaded Apps] Failed to create audit post for topic #{review.topic_id}: #{e.message}")
  end

  def review_params
    params.require(:review).permit(
      :app_name,
      :app_category,
      :apk_link,
      :apk_version,
      :author_rating,
      :app_description,
      :known_issues,
      :apk_checksum,
      screenshot_urls: [],
    )
  end

  # icon_url lives on the topic as a custom field, not on ApkReview, so it's
  # handled separately from review_params. nil param = client didn't send the
  # field (don't touch); empty string = explicit clear.
  def update_topic_icon_url(topic, raw)
    return if raw.nil? || topic.nil?

    cleaned = raw.to_s.strip
    return if topic.custom_fields["apk_icon_url"].to_s == cleaned

    topic.custom_fields["apk_icon_url"] = cleaned
    topic.save_custom_fields
  end

  # mmd_dedicated is a boolean topic custom field (not an ApkReview column),
  # handled separately from review_params. nil param = client didn't send the
  # field (don't touch); otherwise cast to a canonical "true"/"false" string.
  def update_topic_mmd_dedicated(topic, raw)
    return if raw.nil? || topic.nil?

    value = ActiveModel::Type::Boolean.new.cast(raw) ? "true" : "false"
    return if topic.custom_fields["apk_mmd_dedicated"].to_s == value

    topic.custom_fields["apk_mmd_dedicated"] = value
    topic.save_custom_fields
  end
end
