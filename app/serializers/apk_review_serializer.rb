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
    object.topic&.custom_fields&.dig("apk_inkapps_url").presence
  end

  def icon_url
    url = object.topic&.custom_fields&.dig("apk_icon_url").to_s.strip
    url.presence
  end

  # Forum 2.0: newest first, at most ten. Before the first release the current version stands alone.
  def versions
    rows = ApkVersion.where(topic_id: object.topic_id).newest_first.limit(10).to_a
    if rows.empty?
      return [{ version: object.apk_version.to_s.sub(/\A[vV]/, ""), changelog: nil, released_at: object.updated_at, current: true }]
    end
    rows.each_with_index.map do |v, i|
      { version: v.version.to_s.sub(/\A[vV]/, ""), changelog: v.changelog, released_at: v.released_at, current: i.zero? }
    end
  end

  def verified_by_mudita
    object.topic&.custom_fields&.dig("apk_verified_by_mudita") == "true"
  end

  def featured
    object.topic&.custom_fields&.dig("apk_featured") == "true"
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
    object.topic&.custom_fields&.dig("apk_author_is_developer") == "true"
  end

  def mmd_dedicated
    object.topic&.custom_fields&.dig("apk_mmd_dedicated") == "true"
  end

  private

  def community_data
    @community_data ||= ApkReview.community_rating_for(object.topic_id)
  end
end
