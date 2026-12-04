module Storage
  # Apenas anexos destinados ao site público; documentos e arquivos privados
  # nunca entram nesta publicação. O original continua intacto.
  module PublicImageVariants
    HERO = [[640, 1138], [900, 1600], [1440, 810], [1920, 1080]].map do |size|
      { resize_to_limit: size, format: :webp, quality: 82, strip: true }
    end.freeze
    CARD = [[360, 270], [540, 405], [720, 540]].map do |size|
      { resize_to_fill: size, format: :webp, quality: 82, strip: true }
    end.freeze
    BANNER = [[1440, 360], [768, 845]].map do |size|
      { resize_to_limit: size, format: :webp, quality: 82, strip: true }
    end.freeze
    # Reutiliza os tamanhos existentes: nenhuma cópia nova só para trocar a URL.
    GALLERY = (
      [[480, 360], [800, 600], [1200, 900], [1920, 1440], [640, 360], [960, 540], [1400, 788], [520, 400]].map do |size|
        { resize_to_limit: size, format: :webp }
      end + [[360, 260], [520, 376], [720, 520], [560, 420], [640, 480]].map do |size|
        { resize_to_fill: size, format: :webp }
      end
    ).freeze
    BUILDER = { resize_to_limit: [900, 900], format: :webp, quality: 82, strip: true }.freeze
    BUILDER_CONTENT = BUILDER.merge(resize_to_limit: [1600, 1600]).freeze
    BUILDER_COVER = BUILDER.merge(resize_to_limit: [1920, 1000]).freeze
    BUILDER_MOBILE = BUILDER.merge(resize_to_limit: [900, 1300]).freeze
    ATTACHMENTS = {
      "LandingPageBlock" => %w[image_desktop image_mobile item_images],
      "HomeHeroSlide" => %w[image],
      "HomeSetting" => %w[hero_background_desktop hero_background_mobile],
      "Banner" => %w[image_desktop image_mobile],
      "Habitation" => %w[photos],
      "PropertySetting" => %w[card_cta_image]
    }.freeze

    def self.define(attachment, transformations)
      transformations.each_with_index do |options, index|
        attachment.variant :"public_web_#{index}", **options, preprocessed: true
      end
    end

    def self.publish(blob, transformations)
      return unless publishable?(transformations)
      attachment = blob.attachments.detect do |item|
        next false unless public_attachment_type?(item)

        item.record.present? && gallery_attachment_allowed?(item, transformations)
      end
      return unless attachment

      record = attachment.record
      tenant = record.respond_to?(:tenant) ? record.tenant : record.home_setting&.tenant
      return if tenant.nil?
      return unless Storage::PublicPropertyPhoto.public_photos_enabled?(tenant: tenant)

      variant_blob = blob.variant(**transformations.deep_symbolize_keys).image.blob
      return if variant_blob.metadata["public_web_image"] && variant_blob.metadata["public_web_cache"]
      return unless Storage::PublicPropertyPhoto.publish_blob!(variant_blob)

      Storage::PublicPropertyPhoto.cache_public_blob!(variant_blob)
      variant_blob.update!(metadata: variant_blob.metadata.merge("public_web_image" => true, "public_web_cache" => true, "public_web_cdn" => Storage::PublicPropertyPhoto.public_cdn_available?(variant_blob)))
      Rails.cache.write(
        Storage::PublicCdnImageUrl.variant_existence_cache_key(blob.id, variant_blob.id),
        true, expires_in: Storage::PublicCdnImageUrl::VARIANT_EXISTING_TTL
      )
      # A URL de fallback continua válida. Agrupa a troca para URLs diretas durante
      # lotes de imagens, sem invalidar o HTML a cada tamanho processado.
      if Rails.cache.write("public_image_page_refresh/v1/tenant/#{tenant.id}", true, expires_in: 30.seconds, unless_exist: true)
        PublicSite::PageVersion.bump(tenant.id)
      end
    end

    def self.publishable?(transformations)
      (HERO + CARD + BANNER + GALLERY + [BUILDER, BUILDER_CONTENT, BUILDER_COVER, BUILDER_MOBILE]).include?(transformations.deep_symbolize_keys)
    end

    def self.public_attachment_type?(attachment)
      ATTACHMENTS.fetch(attachment.record_type, []).include?(attachment.name)
    end

    def self.gallery_attachment_allowed?(attachment, transformations)
      return true unless GALLERY.include?(transformations.deep_symbolize_keys)
      return false unless attachment.record_type == "Habitation" && attachment.name == "photos"

      property = attachment.record
      property.present? && property.publicly_viewable? && !Array(property.site_hidden_photo_ids).map(&:to_i).include?(attachment.id)
    end
  end
end
