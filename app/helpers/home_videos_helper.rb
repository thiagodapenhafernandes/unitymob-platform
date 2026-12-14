module HomeVideosHelper
  def home_property_video_payload(property)
    ([property&.public_short_video_url] + Array(property&.videos)).filter_map { |item| home_video_payload(item) }.first
  end

  def home_section_item_video_payload(item)
    url = item.source_type == "upload" && item.video_file.attached? ? url_for(item.video_file) : item.source_url
    payload = home_video_payload(url)
    return if payload.blank?

    if item.source_type == "upload" && item.video_file.attached?
      payload[:content_type] = item.video_file.blob.content_type if payload[:direct_url].present?
    end
    payload
  end

  def home_property_video_poster(property, video_payload)
    source = property&.primary_image_source
    poster = public_image_url(source, resize_to_fill: [560, 900], format: :webp, force_variant: true, representation_proxy: true) if source.present?
    poster.presence || video_payload[:poster_url].presence || property&.primary_image_url
  end

  def home_video_price_label(property)
    sale = property&.valor_venda_cents.to_i
    rent = property&.valor_locacao_cents.to_i
    cents = sale.positive? ? sale : rent
    return "Preço sob consulta" unless cents.positive?

    suffix = sale.positive? ? "" : public_rental_price_suffix(property)
    "#{number_to_currency(cents / 100.0, unit: "R$", separator: ",", delimiter: ".", precision: 0)}#{suffix}"
  end

  delegate :home_video_payload, :home_video_url, :home_youtube_id, :home_vimeo_id,
           :home_instagram_embed_url, :home_video_content_type, to: PublicSite::VideoUrl
end
