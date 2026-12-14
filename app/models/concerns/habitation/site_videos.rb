module Habitation::SiteVideos
  extend ActiveSupport::Concern

  included do
    normalizes :short_video_url, with: ->(value) { value.to_s.strip.presence }
    validate :short_video_url_is_playable, if: :will_save_change_to_short_video_url?

    scope :with_site_video, -> {
      where(<<~SQL.squish)
        NULLIF(BTRIM(habitations.short_video_url), '') IS NOT NULL
        OR EXISTS (
          SELECT 1
          FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(habitations.videos) = 'array' THEN habitations.videos ELSE '[]'::jsonb END) AS video_items(value)
          WHERE NULLIF(BTRIM(video_items.value), '') IS NOT NULL
            AND (
              video_items.value ~ '^[A-Za-z0-9_-]{11}$'
              OR video_items.value ~* '(youtube\\.com|youtu\\.be|vimeo\\.com)'
              OR video_items.value ~* '\\.(mp4|mov|m4v|webm|ogg|ogv|3gp)(\\?|#|$)'
            )
        )
      SQL
    }

    scope :with_short_video, -> {
      where(<<~SQL.squish)
        NULLIF(BTRIM(habitations.short_video_url), '') IS NOT NULL
        OR EXISTS (
          SELECT 1 FROM jsonb_array_elements_text(
            CASE WHEN jsonb_typeof(habitations.videos) = 'array' THEN habitations.videos ELSE '[]'::jsonb END
          ) AS short_videos(url)
          WHERE short_videos.url ~* '^https?://(www\\.)?youtube\\.com/shorts/[A-Za-z0-9_-]{11}([/?#]|$)'
        )
      SQL
    }
  end

  def public_short_video_url
    short_video_url.presence || Array(videos).find do |url|
      url.is_a?(String) && url.match?(%r{\Ahttps?://(?:www\.)?youtube\.com/shorts/[A-Za-z0-9_-]{11}(?:[/?#]|$)}i)
    end
  end

  private

  def short_video_url_is_playable
    return if short_video_url.blank?
    return if short_video_url.match?(%r{\Ahttps?://}i) && PublicSite::VideoUrl.home_video_payload(short_video_url).present?

    errors.add(:short_video_url, "informe um link de vídeo do YouTube, Instagram, Vimeo ou um arquivo MP4, MOV ou WebM")
  end
end
