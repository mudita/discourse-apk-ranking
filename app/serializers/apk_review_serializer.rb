# frozen_string_literal: true

class ::ApkReviewSerializer < ::ApplicationSerializer
  attributes :id,
             :topic_id,
             :user_id,
             :username,
             :app_name,
             :app_category,
             :apk_link,
             :apk_version,
             :author_rating,
             :app_description,
             :known_issues,
             :screenshot_urls,
             :apk_checksum,
             :last_access_date,
             :community_average,
             :community_count,
             :author_is_developer,
             :mmd_dedicated,
             :icon_url,
             :inkapps_url,
             :created_at,
             :updated_at,
             :versions,
             :verified_by_mudita,
             :featured

  def inkapps_url
    topic_field("apk_inkapps_url").presence
  end

  def icon_url
    url = topic_field("apk_icon_url").to_s.strip
    url.presence
  end

  # Forum 2.0: newest first, at most ten. Before the first release the current version stands alone.
  def versions
    rows = @options[:versions] ? Array(@options[:versions][object.topic_id]).first(10) : ApkVersion.where(topic_id: object.topic_id).newest_first.limit(10).to_a
    current = ApkVersion.plain(object.apk_version)
    list = rows.map { |v| { version: ApkVersion.plain(v.version), changelog: v.changelog, released_at: v.released_at, current: false } }
    # "Current" is the version the review carries (the one on the download button), not simply the newest row.
    # A version set before edits were recorded has no row of its own, so it stands on top (review, 11 Dec 2026).
    if list.empty? || list.first[:version] != current
      list.unshift(version: current, changelog: nil, released_at: object.version_updated_at || object.updated_at, current: true)
    else
      list.first[:current] = true
    end
    list.first(10)
  end

  def verified_by_mudita
    topic_field("apk_verified_by_mudita") == "true"
  end

  def featured
    topic_field("apk_featured") == "true"
  end

  def username
    object.user&.username
  end

  def community_average
    community_data[:average]
  end

  def community_count
    community_data[:count]
  end

  def author_is_developer
    topic_field("apk_author_is_developer") == "true"
  end

  def mmd_dedicated
    topic_field("apk_mmd_dedicated") == "true"
  end

  private

  # a list passes the ratings and the histories of all its apps in (options ratings and versions), and preloads
  # the topic fields; a preloaded topic answers [] only, so the fields are read with []
  def topic_field(name)
    object.topic && object.topic.custom_fields[name]
  end

  def community_data
    @community_data ||= @options[:ratings] ? @options[:ratings][object.topic_id] : ApkReview.community_rating_for(object.topic_id)
  end
end
