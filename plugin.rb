# frozen_string_literal: true

# name: discourse-apk-ranking
# about: Sideloaded Apps Ranking - community-driven app rating system for Mudita Kompakt
# version: 0.3.0
# authors: Mudita
# url: https://github.com/mudita/discourse-apk-ranking
# required_version: 2.7.0

enabled_site_setting :sideloaded_apps_ranking_enabled

register_asset "stylesheets/sideloaded-apps.scss"

module ::DiscourseApkRanking
  # HTML-comment markers used to fence auto-generated content in post raw.
  # Anything between the markers is treated as plugin-owned and gets
  # restored on every edit (see plugin.rb `on(:post_edited)` handler).
  PREFIX_START = "<!-- apk-prefix-start -->"
  PREFIX_END = "<!-- apk-prefix-end -->"
  AUDIT_START = "<!-- apk-audit-start -->"
  AUDIT_END = "<!-- apk-audit-end -->"

  # Strip every plugin-owned block (both reply-prefix and audit) from a
  # raw string. Used when surfacing raw to the composer so the user
  # never sees the markers — server-side hooks always re-apply the
  # canonical block on save, so the round-trip stays consistent.
  def self.strip_plugin_markers(raw)
    return raw if raw.blank?
    raw
      .gsub(/#{Regexp.escape(PREFIX_START)}.*?#{Regexp.escape(PREFIX_END)}\s*/m, "")
      .gsub(/#{Regexp.escape(AUDIT_START)}.*?#{Regexp.escape(AUDIT_END)}\s*/m, "")
      .sub(/\A\s+/, "")
  end

  def self.contains_markers?(raw)
    s = raw.to_s
    s.include?(PREFIX_START) || s.include?(AUDIT_START)
  end

  # Resolve a list of upload URLs (long /uploads/... or short upload://...)
  # to Upload IDs. Used by both the create/edit flow and the queue-protection
  # hook below; missing uploads are silently skipped.
  def self.find_upload_ids_for_urls(urls)
    Array(urls).filter_map do |url|
      sha1 = Upload.sha1_from_short_url(url) || Upload.sha1_from_long_url(url)
      upload = sha1 && Upload.find_by(sha1: sha1)
      upload ||= Upload.find_by("url LIKE ?", "%#{url.split("/").last(3).join("/")}")
      upload&.id
    end
  end

  # Idempotently link the given upload URLs to `target` so Jobs::CleanUpUploads
  # (which deletes orphans after `clean_orphan_uploads_grace_period_hours`,
  # default 48h) keeps the files alive for as long as `target` exists.
  # `target` can be any model — Post for approved reviews, Reviewable for
  # queued ones (so screenshots survive moderation taking longer than 48h).
  def self.protect_screenshot_uploads_for(urls:, target:)
    return if target.nil? || urls.blank?

    upload_ids = find_upload_ids_for_urls(urls)
    return if upload_ids.empty?

    existing_ids = UploadReference.where(target: target).pluck(:upload_id)
    new_ids = upload_ids - existing_ids

    new_ids.each do |uid|
      UploadReference.create!(upload_id: uid, target: target)
    rescue ActiveRecord::RecordNotUnique
      # already exists — safe to ignore
    end
  rescue => e
    Rails.logger.warn(
      "[Sideloaded Apps] Failed to protect uploads for #{target.class}##{target.id}: #{e.message}",
    )
  end
end

register_editable_topic_custom_field(:apk_app_name)
register_editable_topic_custom_field(:apk_app_category)
register_editable_topic_custom_field(:apk_link)
register_editable_topic_custom_field(:apk_version)
register_editable_topic_custom_field(:apk_author_rating)
register_editable_topic_custom_field(:apk_description)
register_editable_topic_custom_field(:apk_known_issues)
register_editable_topic_custom_field(:apk_checksum)
register_editable_topic_custom_field(:apk_rating)
register_editable_topic_custom_field(:apk_screenshot_urls)
register_editable_topic_custom_field(:apk_author_is_developer)
register_editable_topic_custom_field(:apk_icon_url)
register_editable_topic_custom_field(:apk_mmd_dedicated)

after_initialize do
  # Forum 2.0: who counts as the Community Apps team: staff, plus the groups that moderate the apps category
  module ::DiscourseApkRanking
    def self.apps_category
      Category.find_by(slug: SiteSetting.sideloaded_apps_category_slug)
    end

    # Staff, plus the groups that moderate the apps category while core's enable_category_group_moderation is on.
    # This runs for the current user on every page load, so it must not cost a query: the moderating group ids
    # are cached (cleared when a moderation group changes), and the member's own group ids are the ones core has
    # already loaded for the request (review, 11 Dec 2026).
    # who may trigger status notices: staff, or a member of a group with full rights on a tag group holding that
    # status tag; on a forum where the status tags are ordinary tags nobody else does
    def self.status_setter?(user, tag)
      return false unless user
      return true if user.staff?
      tag_groups = TagGroupMembership.joins(:tag).where(tags: { name: tag }).select(:tag_group_id)
      TagGroupPermission
        .where(tag_group_id: tag_groups, permission_type: TagGroupPermission.permission_types[:full])
        .where.not(group_id: Group::AUTO_GROUPS[:everyone])
        .where(group_id: user.group_ids)
        .exists?
    end

    def self.apps_team?(user)
      return false unless user
      return true if user.staff?
      return false unless SiteSetting.enable_category_group_moderation
      ids = apps_moderation_group_ids
      ids.present? && user.in_any_groups?(ids)
    end

    def self.moderation_groups_cache_key
      "apk_ranking_moderation_groups_#{SiteSetting.sideloaded_apps_category_slug}"
    end

    def self.apps_moderation_group_ids
      Discourse.cache.fetch(moderation_groups_cache_key, expires_in: 5.minutes) do
        CategoryModerationGroup.joins(:category).where(categories: { slug: SiteSetting.sideloaded_apps_category_slug }).pluck(:group_id)
      end
    end

    # Checked by Mudita and Featured are the Mudita team's marks: admins and the marks group only, not
    # every staff account, because community moderators are staff in Discourse
    def self.marks_allowed?(user)
      return false unless user
      user.admin? || user.groups.exists?(name: SiteSetting.sideloaded_apps_marks_group)
    end

    # "Checked by Mudita" describes one file. It goes when the version, the checksum or the link changes, and
    # when the link check finds another file under the same link (review, 11 Dec 2026). Removed from the cached
    # fields too, so a later save cannot write it back; the change is written to the staff action log.
    def self.clear_mudita_check(topic, reason, actor = Discourse.system_user)
      return unless topic
      verified = topic.custom_fields.delete("apk_verified_by_mudita")
      topic.custom_fields.delete("apk_verified_at")
      topic.save_custom_fields
      return unless verified == "true"
      StaffActionLogger.new(actor).log_custom("apk_check_cleared", topic_id: topic.id, details: "#{reason}: Checked by Mudita cleared until the team checks again")
    end

    # true when a link check downloaded the file and its checksum is not the stored one
    def self.file_changed?(result)
      result[:status] == "inconsistent" && result[:checksum].present?
    end

    # The first link check of a new app runs when its topic is created or approved. It has a limit as well:
    # 10 per 10 minutes for one author. Over it the app is saved without a first check and the scheduled check,
    # which looks at each link at most once per interval, does it later (review, 11 Dec 2026).
    def self.first_probe_allowed?(user)
      RateLimiter.new(user, "apk_probe_new_app", 10, 10.minutes).performed!(raise_error: false) != false
    end

    def self.create_unchecked_verification(topic_id)
      ApkVerification.create!(
        topic_id: topic_id, availability_status: "unknown", availability_description: "Not checked yet",
        consistency_status: "unknown", consistency_description: "Not checked yet",
      )
    end

    # the category's moderating groups get report messages only while category group moderation is switched on
    def self.apps_moderator_usernames
      return [] unless SiteSetting.enable_category_group_moderation
      ids = apps_moderation_group_ids
      return [] if ids.empty?
      User.joins(:group_users).where(group_users: { group_id: ids }).human_users.distinct.pluck(:username)
    rescue StandardError
      []
    end
  end

  # Forum 2.0: when the team sets a status on an idea or bug, tell the people who follow it: voters, and everyone
  # watching or tracking the topic. Who may set a status is the Status tag group's permissions. The notices go out in a
  # job, so a topic with many followers does not slow the status change, and an error there cannot undo it.
  require_relative "app/jobs/regular/mudita_status_changed"
  on(:topic_tags_changed) do |topic, old_tag_names:, new_tag_names:, user:|
    added = (Array(new_tag_names) - Array(old_tag_names)) & MuditaReports::STATUS.keys
    next unless SiteSetting.mudita_status_notifications_enabled
    next if added.empty? || topic.archetype != Archetype.default
    # only staff, or a member of a group with full rights on a tag group holding that status tag; a forum where the
    # status tags are ordinary tags sends nothing rather than letting anyone notify a topic's followers
    next unless ::DiscourseApkRanking.status_setter?(user, added.last)
    Jobs.enqueue(:mudita_status_changed, topic_id: topic.id, tag: added.last, actor_id: user&.id)
  end
  add_to_serializer(:current_user, :apps_team) { ::DiscourseApkRanking.apps_team?(object) }
  # A hard-deleted topic takes its version history and its reports with it (review, 11 Dec 2026); neither table
  # has a foreign key. The migration of the same date removes the rows left behind earlier.
  add_model_callback(:topic, :after_destroy) do
    ApkVersion.where(topic_id: id).delete_all
    ApkReport.where(topic_id: id).delete_all
  end
  # core removes a category's moderating groups without callbacks on the join rows, so a saved category clears
  # the cache as well
  add_model_callback(CategoryModerationGroup, :after_commit) { Discourse.cache.delete(::DiscourseApkRanking.moderation_groups_cache_key) }
  add_model_callback(:category, :after_commit) { Discourse.cache.delete(::DiscourseApkRanking.moderation_groups_cache_key) }
  # the theme's Display and Keyboard shortcuts choices, kept in hidden user fields, so they follow a member to another
  # computer (Discourse does not send a member's own user fields to their browser)
  add_to_serializer(:current_user, :mf_saved) do
    names = ["Display", "Reading comfort", "Keyboard shortcuts"]
    # the three field ids rarely change: cached, and cleared when a user field is saved
    fields = Discourse.cache.fetch("mf_saved_user_fields", expires_in: 1.hour) { UserField.where(name: names).pluck(:id, :name) }
    keys = fields.map { |id, _| "user_field_#{id}" }
    values = keys.empty? ? {} : (User.custom_fields_for_ids([object.id], keys)[object.id] || {})
    fields.to_h { |id, name| [name, values["user_field_#{id}"]] }.compact
  end

  add_model_callback(UserField, :after_commit) { Discourse.cache.delete("mf_saved_user_fields") }

  require_relative "lib/mudita_reports"
  MuditaReports.register
  require Rails.root.join("app/models/topic_list.rb").to_s
  TopicList.preloaded_custom_fields << "apk_author_is_developer"
  TopicList.preloaded_custom_fields << "apk_icon_url"
  TopicList.preloaded_custom_fields << "apk_mmd_dedicated"
  TopicList.preloaded_custom_fields << "apk_inkapps_url"

  # Ensure topic_opts (containing custom_fields) survives the approval queue
  NewPostManager.add_plugin_payload_attribute(:topic_opts)
  require_relative "lib/link_probe"
  require_relative "app/models/apk_review"
  require_relative "app/models/apk_verification"
  require_relative "app/models/apk_version"
  require_relative "app/models/apk_report"
  require_relative "app/controllers/apk_reviews_controller"
  require_relative "app/controllers/helpful_contributions_controller"
  require_relative "app/serializers/apk_review_serializer"
  require_relative "app/jobs/scheduled/verify_apk_links"

  register_post_custom_field_type("apk_rating", :integer)
  register_post_custom_field_type("apk_audit_raw", :string)

  # Forum 2.0: what a member does quietly stays theirs. Read time, days visited, topics viewed,
  # posts read, last seen, profile views and who invited them are sent only to the member, staff and the Mudita
  # team group. The theme hides them with CSS; this keeps them out of the page data too.
  module ::DiscourseApkRanking::PrivateNumbers
    # whether the viewer is in the Mudita team group, asked once per request (the guardian lives for one request),
    # not once for every field of every user card on the page
    def self.team_member?(guardian)
      return false unless guardian&.user
      known = guardian.instance_variable_get(:@mudita_team_member)
      return known unless known.nil?
      guardian.instance_variable_set(
        :@mudita_team_member,
        guardian.user.groups.exists?(name: SiteSetting.sideloaded_apps_marks_group),
      )
    end

    def mudita_own_or_staff?
      # off unless the setting is on: then core decides alone, as before
      return true unless SiteSetting.sideloaded_apps_ranking_enabled && SiteSetting.mudita_private_profile_numbers_enabled
      shown = object.is_a?(User) ? object : object.try(:user)
      viewer = scope&.user
      # the member, staff, and the Mudita team group, as the Guidelines say
      !!viewer &&
        (viewer.id == shown&.id || scope.is_staff? || ::DiscourseApkRanking::PrivateNumbers.team_member?(scope))
    end
  end

  reloadable_patch do
    UserSummarySerializer.include(::DiscourseApkRanking::PrivateNumbers)
    UserSummarySerializer.prepend(
      Module.new do
        %i[topics_entered posts_read_count days_visited time_read recent_time_read].each do |field|
          define_method(:"include_#{field}?") { super() && mudita_own_or_staff? }
        end
      end,
    )
    [UserCardSerializer, UserSerializer].each { |k| k.include(::DiscourseApkRanking::PrivateNumbers) }
    UserCardSerializer.prepend(
      Module.new do
        %i[time_read recent_time_read last_seen_at].each do |field|
          define_method(:"include_#{field}?") { (defined?(super) ? super() : true) && mudita_own_or_staff? }
        end
      end,
    )
    # Discourse caches a profile summary for an hour per viewer; the key also says whether this viewer may see the
    # numbers, so turning the setting on, or leaving the team group, takes effect at once
    UsersController.prepend(
      Module.new do
        private

        def summary_cache_key(user)
          private_on = SiteSetting.sideloaded_apps_ranking_enabled && SiteSetting.mudita_private_profile_numbers_enabled
          return super unless private_on
          allowed = current_user && (current_user.id == user.id || guardian.is_staff? || ::DiscourseApkRanking::PrivateNumbers.team_member?(guardian))
          "#{super}:mudita_numbers_#{allowed ? 1 : 0}"
        end
      end,
    )
    # the user directory lists the same numbers per member
    DirectoryItemSerializer.include(::DiscourseApkRanking::PrivateNumbers)
    DirectoryItemSerializer.prepend(
      Module.new do
        private

        def attributes
          hash = super
          return hash if mudita_own_or_staff?
          hash.except(:time_read, :days_visited, :topics_entered, :posts_read)
        end
      end,
    )
    # an inviter's list of who joined through their invites shows the invitees' numbers too
    InvitedUserRecordSerializer.include(::DiscourseApkRanking::PrivateNumbers)
    InvitedUserRecordSerializer.prepend(
      Module.new do
        %i[time_read days_visited topics_entered posts_read_count last_seen_at].each do |field|
          define_method(:"include_#{field}?") { (defined?(super) ? super() : true) && mudita_own_or_staff? }
        end
      end,
    )
    # group member lists (also the Helpful contributions group) show "last seen" too
    GroupUserWithCustomFieldsSerializer.include(::DiscourseApkRanking::PrivateNumbers)
    GroupUserWithCustomFieldsSerializer.prepend(
      Module.new do
        define_method(:include_last_seen_at?) { super() && mudita_own_or_staff? }
      end,
    )
    UserSerializer.prepend(
      Module.new do
        %i[profile_view_count invited_by].each do |field|
          define_method(:"include_#{field}?") { (defined?(super) ? super() : true) && mudita_own_or_staff? }
        end
      end,
    )
  end

  # Hide plugin-owned marker blocks from the composer when a post is
  # loaded for editing. Server-side `on(:post_edited)` always re-applies
  # the canonical block on save, so stripping here does not affect
  # persistence — it only prevents the user from seeing or deleting the
  # HTML-comment markers in the editor.
  reloadable_patch do
    PostSerializer.prepend(
      Module.new do
        def raw
          original = super
          return original unless ::DiscourseApkRanking.contains_markers?(original)
          ::DiscourseApkRanking.strip_plugin_markers(original)
        end
      end,
    )
  end

  # ── Helper: protect screenshot uploads from cleanup ──
  # Links uploads to the topic's first post so Jobs::CleanUpUploads keeps
  # them alive. For queued posts (no Post yet) see :reviewable_created hook
  # below — it links to the Reviewable instead.
  def self.ensure_screenshot_upload_references(topic_id, screenshot_urls)
    post = Post.find_by(topic_id: topic_id, post_number: 1)
    ::DiscourseApkRanking.protect_screenshot_uploads_for(urls: screenshot_urls, target: post)
  end

  add_to_serializer(:reviewable_queued_post, :apk_review_data) do
    topic_opts = object.payload&.dig("topic_opts") || {}
    cf = topic_opts["custom_fields"] || {}
    return nil if cf["apk_app_name"].blank?

    {
      app_name: cf["apk_app_name"],
      app_category: cf["apk_app_category"] || "other",
      apk_link: cf["apk_link"] || "",
      apk_version: cf["apk_version"] || "",
      author_rating: ApkReview.author_rating_from(cf),
      app_description: cf["apk_description"] || "",
      known_issues: cf["apk_known_issues"] || "",
      apk_checksum: cf["apk_checksum"] || "",
      author_is_developer: cf["apk_author_is_developer"] == "true",
      mmd_dedicated: cf["apk_mmd_dedicated"] == "true",
      icon_url: cf["apk_icon_url"] || "",
      screenshot_urls:
        begin
          JSON.parse(cf["apk_screenshot_urls"] || "[]")
        rescue JSON::ParserError
          []
        end,
    }
  end

  # ── Ensure app-category tags + tag group exist ────
  TAG_GROUP_NAME = "Sideloaded App Category"

  ensure_app_category_tags =
    lambda do
      return unless SiteSetting.sideloaded_apps_ranking_enabled

      tag_group =
        TagGroup.find_by("LOWER(name) = ?", TAG_GROUP_NAME.downcase) ||
          TagGroup.create!(name: TAG_GROUP_NAME)

      ApkReview::APP_CATEGORIES.each do |cat_name|
        tag_name = "app-#{cat_name}"
        tag = Tag.find_by_name(tag_name) || Tag.create!(name: tag_name)
        TagGroupMembership.find_or_create_by!(tag: tag, tag_group: tag_group)
      end

      slug = SiteSetting.sideloaded_apps_category_slug
      category = Category.find_by(slug: slug)
      if category && !CategoryTagGroup.exists?(category: category, tag_group: tag_group)
        CategoryTagGroup.create!(category: category, tag_group: tag_group)
      end

      # Backfill tags on existing untagged review topics
      if category
        guardian = Guardian.new(Discourse.system_user)
        ApkReview
          .where(topic_id: Topic.where(category_id: category.id).select(:id))
          .find_each do |review|
            topic = review.topic
            next unless topic
            tag_name = "app-#{review.app_category}"
            next if topic.tags.exists?(name: tag_name)
            DiscourseTagging.tag_topic_by_names(topic, guardian, [tag_name], append: true)
          end
      end
    rescue => e
      Rails.logger.warn("[Sideloaded Apps] Failed to ensure tags: #{e.message}")
    end

  ensure_app_category_tags.call

  # ── Routes ──────────────────────────────────────────
  Discourse::Application.routes.append do
    get "/sideloaded-apps/reviews" => "apk_reviews#index"
    get "/sideloaded-apps/reviews/:id" => "apk_reviews#show"
    post "/sideloaded-apps/reviews" => "apk_reviews#create"
    put "/sideloaded-apps/reviews/:id" => "apk_reviews#update"
    put "/sideloaded-apps/reviews/:topic_id/inkapps" => "apk_reviews#update_inkapps"
    post "/sideloaded-apps/rate" => "apk_reviews#rate"
    post "/sideloaded-apps/track-download" => "apk_reviews#track_download"
    post "/sideloaded-apps/validate-link" => "apk_reviews#validate_link"
    post "/sideloaded-apps/compute-checksum" => "apk_reviews#compute_checksum"
    post "/sideloaded-apps/verify-now" => "apk_reviews#verify_now"
    post "/sideloaded-apps/report-outdated" => "apk_reviews#report_outdated"
    get "/sideloaded-apps/top" => "apk_reviews#top"
    get "/sideloaded-apps/catalog" => "apk_reviews#catalog"
    post "/sideloaded-apps/release" => "apk_reviews#release"
    get "/sideloaded-apps/queue" => "apk_reviews#queue"
    get "/sideloaded-apps/insights" => "apk_reviews#insights"
    post "/sideloaded-apps/reports/:id/resolve" => "apk_reviews#resolve_report"
    post "/sideloaded-apps/mark" => "apk_reviews#mark"
    # Forum 2.0: Helpful contributions, the opt-in leaderboard
    get "/helpful-contributions" => "helpful_contributions#show"
  end

  # ── Topic preload helpers ───────────────────────────
  add_to_class(:topic, :preload_apk_review_data) { |data| @apk_review_data = data }
  add_to_class(:topic, :preload_apk_community_rating) { |data| @apk_community_rating = data }

  add_to_class(:topic, :apk_review_data) do
    return @apk_review_data if defined?(@apk_review_data)
    review = ApkReview.find_by(topic_id: id)
    @apk_review_data =
      if review
        {
          app_name: review.app_name,
          app_category: review.app_category,
          author_rating: review.author_rating,
          last_access_date: review.last_access_date,
          version_updated_at: review.version_updated_at,
        }
      end
  end

  add_to_class(:topic, :apk_community_rating) do
    return @apk_community_rating if defined?(@apk_community_rating)
    @apk_community_rating = ApkReview.community_rating_for(id)
  end

  # ── Bulk preload for topic lists ────────────────────
  TopicList.on_preload do |topics, topic_list|
    next unless SiteSetting.sideloaded_apps_ranking_enabled

    slug = SiteSetting.sideloaded_apps_category_slug
    apk_topics = topics.select { |t| t.category&.slug == slug }
    next if apk_topics.empty?

    reviews = ApkReview.where(topic_id: apk_topics.map(&:id)).index_by(&:topic_id)
    community_stats = ApkReview.community_stats_for(reviews.keys)

    apk_topics.each do |topic|
      review = reviews[topic.id]
      topic.preload_apk_review_data(
        if review
          {
            app_name: review.app_name,
            app_category: review.app_category,
            author_rating: review.author_rating,
            last_access_date: review.last_access_date,
            version_updated_at: review.version_updated_at,
          }
        end,
      )

      # Community ratings only apply to actual reviews. Info posts (no
      # ApkReview) must never carry a rating — preload nil so the list renders
      # the "—" placeholder instead of a star value.
      if review
        topic.preload_apk_community_rating(community_stats[topic.id] || { average: 0.0, count: 0 })
      else
        topic.preload_apk_community_rating(nil)
      end
    end

    (topics - apk_topics).each do |topic|
      topic.preload_apk_review_data(nil)
      topic.preload_apk_community_rating(nil)
    end
  end

  # ── Topic View serializers ─────────────────────────
  add_to_serializer(:topic_view, :apk_review) do
    return nil unless object.topic.category&.slug == SiteSetting.sideloaded_apps_category_slug

    review = ApkReview.find_by(topic_id: object.topic.id)
    return nil unless review

    ApkReviewSerializer.new(review, root: false).as_json
  end

  add_to_serializer(:topic_view, :apk_user_rating) do
    return nil unless object.topic.category&.slug == SiteSetting.sideloaded_apps_category_slug
    return nil unless scope.user

    ApkReview.user_rating_for(object.topic.id, scope.user.id)
  end

  add_to_serializer(:topic_view, :apk_verification) do
    return nil unless object.topic.category&.slug == SiteSetting.sideloaded_apps_category_slug

    verification = ApkVerification.find_by(topic_id: object.topic.id)
    return nil unless verification

    {
      availability_status: verification.availability_status,
      consistency_status: verification.consistency_status,
      last_checked_at: verification.last_checked_at,
      availability_description: verification.availability_description,
      consistency_description: verification.consistency_description,
      link_type: verification.link_type,
    }
  end

  # ── Topic List Item serializers ─────────────────────
  add_to_serializer(:topic_list_item, :apk_app_name) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.apk_review_data&.dig(:app_name)
  end

  add_to_serializer(:topic_list_item, :apk_app_category) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.apk_review_data&.dig(:app_category)
  end

  add_to_serializer(:topic_list_item, :apk_community_average) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.apk_community_rating&.dig(:average)
  end

  add_to_serializer(:topic_list_item, :apk_community_plain_average) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.apk_community_rating&.dig(:plain_average)
  end

  add_to_serializer(:topic_list_item, :apk_community_count) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.apk_community_rating&.dig(:count)
  end

  add_to_serializer(:topic_list_item, :apk_last_access_date) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.apk_review_data&.dig(:last_access_date)
  end

  add_to_serializer(:topic_list_item, :apk_version_updated_at) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.apk_review_data&.dig(:version_updated_at)
  end

  add_to_serializer(:topic_list_item, :apk_author_is_developer) do
    return false unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.custom_fields["apk_author_is_developer"] == "true"
  end

  add_to_serializer(:topic_list_item, :apk_mmd_dedicated) do
    return false unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.custom_fields["apk_mmd_dedicated"] == "true"
  end

  add_to_serializer(:topic_list_item, :apk_icon_url) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    url = object.custom_fields["apk_icon_url"].to_s.strip
    url.present? ? url : nil
  end

  add_to_serializer(:topic_list_item, :apk_inkapps_url) do
    return nil unless object.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.custom_fields["apk_inkapps_url"].presence
  end

  add_to_serializer(:topic_view, :apk_can_manage_inkapps) do
    return false unless object.topic.category&.slug == SiteSetting.sideloaded_apps_category_slug
    ApkReview.inkapps_editor?(scope.user)
  end

  add_to_serializer(:topic_view, :apk_author_is_developer) do
    return false unless object.topic.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.topic.custom_fields["apk_author_is_developer"] == "true"
  end

  add_to_serializer(:topic_view, :apk_mmd_dedicated) do
    return false unless object.topic.category&.slug == SiteSetting.sideloaded_apps_category_slug
    object.topic.custom_fields["apk_mmd_dedicated"] == "true"
  end

  add_to_serializer(:topic_view, :apk_icon_url) do
    return nil unless object.topic.category&.slug == SiteSetting.sideloaded_apps_category_slug
    url = object.topic.custom_fields["apk_icon_url"].to_s.strip
    url.present? ? url : nil
  end

  # ── Exclude sideloaded apps from homepage topic list ─
  TopicQuery.add_custom_filter(:exclude_sideloaded_from_homepage) do |results, topic_query|
    if topic_query.options[:category_id].blank? && topic_query.options[:no_subcategories].nil?
      slug = SiteSetting.sideloaded_apps_category_slug
      apk_category = Category.find_by(slug: slug)
      results = results.where.not(category_id: apk_category.id) if apk_category
    end
    results
  end

  # ── Topic list ordering ─────────────────────────────
  register_modifier(
    :topic_query_apply_ordering_result,
  ) do |result, sort_column, sort_dir, options, topic_query|
    category_id = topic_query.options[:category_id]
    category_slug = category_id ? Category.where(id: category_id).pick(:slug) : nil

    next result unless category_slug == SiteSetting.sideloaded_apps_category_slug

    direction = sort_dir == "ASC" ? "ASC" : "DESC"
    # Mirrors core's prioritize_pinned_topics: a pin the user dismissed
    # (cleared_pinned_at) no longer counts. The tu join exists only for logged-in users.
    pinned_condition = "topics.pinned_at IS NOT NULL"
    if topic_query.user
      pinned_condition +=
        " AND (tu.cleared_pinned_at IS NULL OR topics.pinned_at > tu.cleared_pinned_at)"
    end
    pinned_first = "CASE WHEN #{pinned_condition} THEN 0 ELSE 1 END ASC"
    column_sort =
      if sort_column == "op_likes"
        "(SELECT like_count FROM posts p3 WHERE p3.topic_id = topics.id AND p3.post_number = 1)"
      elsif (column = TopicQuery::SORTABLE_MAPPING.except("activity", "category")[sort_column])
        "topics.#{column}"
      end

    if sort_column == "default"
      # Clicking the "Topic" column header → sort alphabetically by title
      result.order(Arel.sql("#{pinned_first}, LOWER(topics.title) #{direction}"))
    elsif sort_column == "community_rating"
      # pinned_first keeps pinned topics on top regardless of rating — core
      # disables its own pin-priority for non-default/activity orders, so this
      # ORDER BY is what keeps pins pinned here.
      # Unrated apps stay last. Equal scores go to the app with more votes,
      # bumped_at is the final deterministic tie-break.
      rank = ApkReview.community_score_sql("community_ratings")

      result.joins(
        "LEFT JOIN (#{ApkReview.community_stats_sql}) community_ratings " \
          "ON community_ratings.topic_id = topics.id",
      ).order(
        Arel.sql(
          "#{pinned_first}, " \
            "COALESCE(#{rank}, 0) #{direction}, " \
            "COALESCE(community_ratings.community_count, 0) DESC, " \
            "topics.bumped_at DESC",
        ),
      )
    elsif column_sort
      # Core keeps pins on top only for the activity order, so every other
      # sortable column has to put them first here.
      result.order(Arel.sql("#{pinned_first}, #{column_sort} #{direction}"))
    else
      result
    end
  end

  # ── Auto-create ApkReview on topic creation ─────────
  on(:topic_created) do |topic, opts, user|
    next unless SiteSetting.sideloaded_apps_ranking_enabled
    next unless topic.category&.slug == SiteSetting.sideloaded_apps_category_slug

    cf = topic.custom_fields
    app_name = cf["apk_app_name"]
    next if app_name.blank?

    rating = ApkReview.author_rating_from(cf)

    app_category = cf["apk_app_category"] || "other"

    apk_link = cf["apk_link"] || ""
    apk_checksum = cf["apk_checksum"]

    screenshot_urls_raw = cf["apk_screenshot_urls"]
    screenshot_urls =
      if screenshot_urls_raw.present?
        begin
          JSON.parse(screenshot_urls_raw)
        rescue JSON::ParserError
          []
        end
      else
        []
      end

    ApkReview.create!(
      topic_id: topic.id,
      user_id: user.id,
      app_name: app_name,
      app_category: app_category,
      apk_link: apk_link,
      apk_version: cf["apk_version"] || "",
      author_rating: rating,
      app_description: cf["apk_description"] || "",
      known_issues: cf["apk_known_issues"],
      apk_checksum: apk_checksum,
      screenshot_urls: screenshot_urls,
      last_access_date: Time.current,
    )

    ensure_screenshot_upload_references(topic.id, screenshot_urls)

    tag_name = "app-#{app_category}"
    DiscourseTagging.tag_topic_by_names(
      topic,
      Guardian.new(Discourse.system_user),
      [tag_name],
      append: true,
    )

    if apk_link.present? && !::DiscourseApkRanking.first_probe_allowed?(user)
      ::DiscourseApkRanking.create_unchecked_verification(topic.id)
    elsif apk_link.present?
      probe = ::DiscourseApkRanking::LinkProbe.probe(apk_link, open_timeout: 5, read_timeout: 5)
      link_available = probe.error.nil? && probe.code&.between?(200, 299)

      ApkVerification.create!(
        topic_id: topic.id,
        availability_status: link_available ? "available" : "unavailable",
        availability_description:
          link_available ? "Link verified at submission" : "Link was not accessible at submission",
        consistency_status: apk_checksum.present? ? "consistent" : "unknown",
        consistency_description:
          apk_checksum.present? ? "Checksum computed at submission" : "No checksum available",
        last_computed_checksum: apk_checksum,
        link_type: probe.link_type,
        last_checked_at: Time.current,
      )
    end
  rescue => e
    Rails.logger.error(
      "[Sideloaded Apps] Failed to create review for topic #{topic.id}: #{e.message}",
    )
  end

  # ── Protect screenshot uploads while a queued review awaits moderation ──
  # Without this, Jobs::CleanUpUploads deletes the screenshots after
  # `clean_orphan_uploads_grace_period_hours` (default 48h) because the
  # post doesn't exist yet — so anything sitting in the queue longer than
  # that loses its images. Linking to the Reviewable bridges the gap; once
  # approved, :approved_post links them to the Post too.
  on(:reviewable_created) do |reviewable|
    next unless SiteSetting.sideloaded_apps_ranking_enabled
    next unless reviewable.is_a?(ReviewableQueuedPost)

    payload = reviewable.payload || {}
    topic_opts = payload["topic_opts"] || {}
    cf = topic_opts["custom_fields"] || {}

    next if cf["apk_app_name"].blank?

    raw = cf["apk_screenshot_urls"]
    next if raw.blank?

    screenshot_urls =
      begin
        JSON.parse(raw)
      rescue JSON::ParserError
        []
      end

    ::DiscourseApkRanking.protect_screenshot_uploads_for(urls: screenshot_urls, target: reviewable)
  end

  # ── Handle topics approved from the review queue ────
  on(:approved_post) do |reviewable, post|
    next unless SiteSetting.sideloaded_apps_ranking_enabled
    next unless post.post_number == 1

    topic = post.topic
    next unless topic
    next unless topic.category&.slug == SiteSetting.sideloaded_apps_category_slug

    # Already processed by :topic_created hook (admin bypass)
    next if ApkReview.exists?(topic_id: topic.id)

    payload = reviewable.payload || {}
    topic_opts = payload["topic_opts"] || {}
    cf = topic_opts["custom_fields"] || {}

    app_name = cf["apk_app_name"]
    next if app_name.blank?

    topic.custom_fields.merge!(cf)
    topic.save_custom_fields

    user = post.user
    rating = ApkReview.author_rating_from(cf)
    app_category = cf["apk_app_category"] || "other"
    apk_link = cf["apk_link"] || ""
    apk_checksum = cf["apk_checksum"]

    screenshot_urls_raw = cf["apk_screenshot_urls"]
    screenshot_urls =
      if screenshot_urls_raw.present?
        begin
          JSON.parse(screenshot_urls_raw)
        rescue JSON::ParserError
          []
        end
      else
        []
      end

    ApkReview.create!(
      topic_id: topic.id,
      user_id: user.id,
      app_name: app_name,
      app_category: app_category,
      apk_link: apk_link,
      apk_version: cf["apk_version"] || "",
      author_rating: rating,
      app_description: cf["apk_description"] || "",
      known_issues: cf["apk_known_issues"],
      apk_checksum: apk_checksum,
      screenshot_urls: screenshot_urls,
      last_access_date: Time.current,
    )

    ensure_screenshot_upload_references(topic.id, screenshot_urls)

    tag_name = "app-#{app_category}"
    DiscourseTagging.tag_topic_by_names(
      topic,
      Guardian.new(Discourse.system_user),
      [tag_name],
      append: true,
    )

    if apk_link.present? && !::DiscourseApkRanking.first_probe_allowed?(user)
      ::DiscourseApkRanking.create_unchecked_verification(topic.id)
    elsif apk_link.present?
      probe = ::DiscourseApkRanking::LinkProbe.probe(apk_link, open_timeout: 5, read_timeout: 5)
      link_available = probe.error.nil? && probe.code&.between?(200, 299)

      ApkVerification.create!(
        topic_id: topic.id,
        availability_status: link_available ? "available" : "unavailable",
        availability_description:
          link_available ? "Link verified at submission" : "Link was not accessible at submission",
        consistency_status: apk_checksum.present? ? "consistent" : "unknown",
        consistency_description:
          apk_checksum.present? ? "Checksum computed at submission" : "No checksum available",
        last_computed_checksum: apk_checksum,
        link_type: probe.link_type,
        last_checked_at: Time.current,
      )
    end
  rescue => e
    Rails.logger.error(
      "[Sideloaded Apps] Failed to process approved review for post #{post&.id}: #{e.message}",
    )
  end

  # ── Helpers for reply auto-prefix (version + rating) ──
  def self.apk_reply_prefix_for(post, user, override_rating: nil)
    review = ApkReview.find_by(topic_id: post.topic_id)
    return nil unless review

    is_topic_author = post.topic.user_id == user.id
    effective_rating =
      override_rating ||
        (!is_topic_author ? ApkReview.user_rating_for(post.topic_id, user.id) : nil)

    lines = ["> #{I18n.t("js.sideloaded_apps.reply_version_prefix")} #{review.apk_version}"]
    if is_topic_author && review.author_rating
      author_stars = "\u2605" * review.author_rating + "\u2606" * (5 - review.author_rating)
      lines << "> #{I18n.t("js.sideloaded_apps.reply_author_rating_prefix")} #{author_stars} · #{I18n.t("js.sideloaded_apps.reply_author_badge")}"
    elsif effective_rating&.between?(1, 5)
      stars = "\u2605" * effective_rating + "\u2606" * (5 - effective_rating)
      lines << "> #{I18n.t("js.sideloaded_apps.reply_user_rating_prefix")} #{stars}"
    end

    "#{::DiscourseApkRanking::PREFIX_START}\n#{lines.join("\n")}\n#{::DiscourseApkRanking::PREFIX_END}\n\n"
  end

  # Normalize typographic quotes (Discourse's typographer rewrites
  # straight ASCII apostrophes to curly ones in stored raw, so a naive
  # string compare against the I18n key would miss them).
  def self.apk_normalize_quotes(str)
    str.to_s.tr("\u2018\u2019\u201B\u2032", "'").tr("\u201C\u201D\u2033", '"')
  end

  # Strip the auto-prefix block from `raw`. Primary strategy: cut
  # everything between the HTML-comment markers, regardless of the
  # content inside (so user edits within the block disappear on save).
  # Fallback: for posts created before the marker was introduced (or if
  # a user deleted the markers), drop any line containing one of the
  # prefix labels.
  def self.apk_strip_reply_prefix(raw)
    return raw if raw.blank?

    cleaned =
      raw.gsub(
        /#{Regexp.escape(::DiscourseApkRanking::PREFIX_START)}.*?#{Regexp.escape(::DiscourseApkRanking::PREFIX_END)}\s*/m,
        "",
      )

    version_key = apk_normalize_quotes(I18n.t("js.sideloaded_apps.reply_version_prefix"))
    user_key = apk_normalize_quotes(I18n.t("js.sideloaded_apps.reply_user_rating_prefix"))
    author_key = apk_normalize_quotes(I18n.t("js.sideloaded_apps.reply_author_rating_prefix"))
    prefix_keys = [version_key, user_key, author_key, "Review for version"].uniq

    kept =
      cleaned.lines.reject do |line|
        stripped = apk_normalize_quotes(line.strip.sub(/\A>+\s*/, ""))
        next false if stripped.empty?
        prefix_keys.any? { |k| stripped.include?(k) }
      end

    # Drop leading blank lines and collapse any run of 3+ consecutive
    # newlines (left where a prefix block was removed) into 2.
    kept.join.sub(/\A\s+/, "").gsub(/\n{3,}/, "\n\n")
  end

  # Remove the audit block (wrapped by AUDIT markers) from `raw`. Any
  # user-added content outside the markers survives and is returned.
  def self.apk_strip_audit_block(raw)
    return raw if raw.blank?
    raw.gsub(
      /#{Regexp.escape(::DiscourseApkRanking::AUDIT_START)}.*?#{Regexp.escape(::DiscourseApkRanking::AUDIT_END)}\s*/m,
      "",
    ).sub(/\A\s+/, "")
  end

  # ── Persist reply star rating + auto-prefix ──────────
  on(:post_created) do |post, opts, user|
    next unless SiteSetting.sideloaded_apps_ranking_enabled
    next if post.post_number == 1
    next unless post.topic&.category&.slug == SiteSetting.sideloaded_apps_category_slug

    # Only review topics are ratable. Info posts (tutorials/FAQ, no ApkReview)
    # get no rating persistence and no auto-prefix.
    next unless ApkReview.exists?(topic_id: post.topic_id)

    is_topic_author = post.topic.user_id == user.id

    # Discourse 3.2+ moved meta_data into topic_opts[:custom_fields]
    rating_raw = opts.dig(:topic_opts, :custom_fields, "apk_rating")
    rating = rating_raw.to_i if rating_raw.present?

    if !is_topic_author && rating&.between?(1, 5)
      # Update standalone rating (PluginStore) — always overwrite
      PluginStore.set("sideloaded_ratings", "t#{post.topic_id}_u#{user.id}", rating)
      post.custom_fields["apk_rating"] = rating
      post.save_custom_fields
      Rails.logger.info(
        "[Sideloaded Apps] Saved/updated rating #{rating} for user #{user.id} on post #{post.id} in topic #{post.topic_id}",
      )
    end

    # Auto-prefix with version (skip for audit posts from review edits)
    if post.raw.include?(::DiscourseApkRanking::AUDIT_START) ||
         post.raw.include?("Review updated by")
      next
    end

    prefix = apk_reply_prefix_for(post, user, override_rating: rating)
    next unless prefix

    body = apk_strip_reply_prefix(post.raw)
    new_raw = "#{prefix}#{body}"
    if new_raw != post.raw
      post.update_column(:raw, new_raw)
      post.rebake!
    end
  rescue => e
    Rails.logger.error("[Sideloaded Apps] Failed to process reply post #{post.id}: #{e.message}")
  end

  # ── Re-apply auto-prefix on every edit ───────────────
  # Users must not be able to alter version/rating text or tamper with
  # the audit block by editing the post.
  on(:post_edited) do |post, _topic_changed, _revisor|
    next unless SiteSetting.sideloaded_apps_ranking_enabled
    next if post.post_number == 1
    next unless post.topic&.category&.slug == SiteSetting.sideloaded_apps_category_slug

    # Audit post (review edit history): restore canonical audit block
    # from the custom field, keep any user-added body below.
    audit_canonical = post.custom_fields["apk_audit_raw"]
    if audit_canonical.present?
      body = apk_strip_audit_block(post.raw)
      canonical = audit_canonical.sub(/\s*\z/, "")
      new_raw = body.blank? ? "#{canonical}\n" : "#{canonical}\n\n#{body}"

      if new_raw != post.raw
        post.update_column(:raw, new_raw)
        post.rebake!
      end
      next
    end

    prefix = apk_reply_prefix_for(post, post.user)
    next unless prefix

    body = apk_strip_reply_prefix(post.raw)
    new_raw = "#{prefix}#{body}"

    if new_raw != post.raw
      post.update_column(:raw, new_raw)
      post.rebake!
    end
  rescue => e
    Rails.logger.error(
      "[Sideloaded Apps] Failed to re-apply prefix on edited post #{post&.id}: #{e.message}",
    )
  end
end
