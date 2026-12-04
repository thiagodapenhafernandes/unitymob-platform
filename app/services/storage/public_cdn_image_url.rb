require "uri"

module Storage
  class PublicCdnImageUrl
    TRANSFORM_ENQUEUE_TTL = 15.minutes
    VARIANT_MISSING_TTL = 5.minutes
    VARIANT_CLEANUP_TTL = 5.minutes
    # Variants processadas são imutáveis: o positivo pode ser cacheado por
    # horas (sem isso, cada render faz 1 HEAD no S3 por foto — ~200ms).
    # O cleanup de faltantes já invalida esta chave ao destruir o record.
    VARIANT_EXISTING_TTL = 12.hours
    TRANSFORM_FAILURE_METADATA_KEY = "public_variant_failures".freeze
    SOURCE_URL_KEYS = [
      "url",
      :url,
      "url_pequena",
      :url_pequena,
      "url_small",
      :url_small,
      "thumbnail_url",
      :thumbnail_url,
      "url_original",
      :url_original,
      "src",
      :src,
      "link",
      :link,
      "Foto",
      :Foto,
      "FotoOriginal",
      :FotoOriginal,
      "FotoPequena",
      :FotoPequena
    ].freeze

    # Chaves de feed que apontam para versões reduzidas da foto — preferidas
    # quando a view pede resize (comportamento pré-unificação do resolver).
    SMALL_SOURCE_URL_KEYS = [
      "url_pequena",
      :url_pequena,
      "url_small",
      :url_small,
      "thumbnail_url",
      :thumbnail_url,
      "FotoPequena",
      :FotoPequena
    ].freeze

    TRANSFORMATION_KEYS = %i[resize_to_limit resize_to_fill format quality strip].freeze
    BLOCKED_EXTERNAL_IMAGE_HOSTS = [
      "cdn.vistahost.com.br"
    ].freeze
    TRUSTED_EXTERNAL_IMAGE_HOSTS = [
      "dwvimagesv1.b-cdn.net"
    ].freeze

    def self.resolve(source = nil, **options)
      source ||= options if options.present?

      new(source, **options).resolve
    end

    def self.transform_digest(transformations)
      ActiveStorage::Variation.wrap(transformations).digest
    end

    def self.transform_cache_key(blob_id, transformations)
      digest = ActiveStorage::Variation.wrap(transformations).digest
      "storage/public_cdn_image_url/transform/queued/#{blob_id}/#{digest}"
    end

    def self.variant_existence_cache_key(original_blob_id, variant_blob_id)
      "storage/public_cdn_image_url/variant_exists/#{original_blob_id}/#{variant_blob_id}"
    end

    def self.integrity_failed?(blob)
      metadata = blob.metadata.to_h
      metadata["public_integrity_failure"].present? ||
        metadata.fetch(TRANSFORM_FAILURE_METADATA_KEY, {}).to_h.values.any? do |failure|
          failure["error"] == "ActiveStorage::IntegrityError"
        end
    end

    def self.mark_transform_failed(blob:, transformations:, error:)
      digest = transform_digest(transformations)

      blob.with_lock do
        metadata = blob.reload.metadata.to_h.deep_dup
        failures = metadata.fetch(TRANSFORM_FAILURE_METADATA_KEY, {}).to_h
        failures[digest] = { "error" => error.class.name, "recorded_at" => Time.current.iso8601 }
        metadata[TRANSFORM_FAILURE_METADATA_KEY] = failures.to_a.last(10).to_h
        if error.is_a?(ActiveStorage::IntegrityError)
          # A falha é do original e vale para todas as transformações, sem expirar.
          metadata["public_integrity_failure"] = failures[digest]
        end
        blob.update!(metadata: metadata)
      end
    end

    def verify_variant(variant)
      variant_blob_exists?(variant, verify: true)
    end

    def initialize(source, **options)
      @source = source
      @options = options
    end

    # Resolve APENAS imagens NOSSAS (ActiveStorage/blobs no nosso CDN/Spaces).
    # NÃO serve para imagens de DWV: elas ficam na URL própria do DWV, que não
    # baixamos para o Spaces — e o resolver, por design, só aceita/valida o nosso
    # CDN (é pra continuar assim). Para exibir foto DWV, use a URL crua vinda de
    # Habitations::MediaGallery#raw_dwv_pictures, não este resolver.
    def resolve
      return if source.blank?

      attachment = attachment_from_source
      return cdn_url_for_attachment(attachment) if attachment

      blob = blob_from_source
      return cdn_url_for_blob(blob) if blob

      cdn_url_from_source
    end

    private

    attr_reader :source, :options

    def attachment_from_source
      attachment = hash_value("attachment") || hash_value(:attachment)
      return attachment if active_storage_attachment?(attachment)

      return source if active_storage_attachment?(source)

      if source.respond_to?(:attached?) && source.attached?
        source.attachment
      end
    end

    def blob_from_source
      blob = hash_value("blob") || hash_value(:blob)
      return blob if active_storage_blob?(blob)
      return source if active_storage_blob?(source)
    end

    def cdn_url_for_attachment(attachment)
      return if attachment.blank?

      blob = attachment.blob
      variant_url_for(blob, tenant: Storage::PublicPropertyPhoto.attachment_tenant(attachment), attachment: attachment) ||
        Storage::PublicPropertyPhoto.public_url_for_attachment(attachment) ||
        active_storage_path_for_blob(blob)
    rescue StandardError
      nil
    end

    def cdn_url_for_blob(blob)
      variant_url_for(blob) || original_cdn_url_for_blob(blob)
    rescue StandardError
      nil
    end

    def original_cdn_url_for_blob(blob)
      Storage::PublicPropertyPhoto.public_url_for_blob(blob)
    rescue StandardError
      nil
    end

    def active_storage_path_for_blob(blob)
      return if blob.blank?

      routes = Rails.application.routes.url_helpers
      if options.fetch(:proxy, true) && routes.respond_to?(:rails_storage_proxy_path)
        routes.rails_storage_proxy_path(blob, only_path: true)
      else
        routes.rails_blob_path(blob, only_path: true)
      end
    end

    # Quando a view pede resize, serve o variant já processado via rota de
    # representation (URL assinada; dispensa ACL pública no bucket para o blob
    # do variant). Variants ainda não processados são enfileirados
    # (Storage::TransformVariantJob) e a URL original do CDN segue sendo servida
    # até o processamento concluir — nunca processa imagem no request.
    def variant_url_for(blob, tenant: Current.tenant, attachment: nil)
      return if blob.blank?
      return unless variant_requested?
      return unless blob.respond_to?(:variable?) && blob.variable?
      variant = blob.variant(**variant_transformations)
      if variant_processed?(variant) && variant_blob_exists?(variant)
        variant_blob = variant.image.blob
        if variant_blob.metadata["public_web_image"] && Storage::PublicPropertyPhoto.public_photos_enabled?(tenant: tenant)
          url = Storage::PublicPropertyPhoto.public_url_for_blob(variant_blob, tenant: tenant)
          return url if url.present?
        end
        # Derivadas antigas já existem, mas ainda precisam de publicação na fila.
        if !variant_blob.metadata["public_web_image"] && attachment &&
            Storage::PublicImageVariants.publishable?(variant_transformations) &&
            Storage::PublicImageVariants.public_attachment_type?(attachment) &&
            Storage::PublicPropertyPhoto.public_photos_enabled?(tenant: tenant)
          enqueue_variant_processing(blob)
        end
        return representation_path(variant)
      end

      return if transform_failed?(blob)

      enqueue_variant_processing(blob)
      nil
    rescue StandardError => e
      Rails.logger.warn("[public_cdn_image_url] variant fallback blob_id=#{blob&.id} error=#{e.class}: #{e.message}")
      nil
    end

    def variant_requested?
      variant_transformations.present?
    end

    def variant_transformations
      @variant_transformations ||= begin
        options.slice(*TRANSFORMATION_KEYS).compact
      end
    end

    def variant_processed?(variant)
      variant.respond_to?(:processed?, true) && variant.send(:processed?)
    end

    def variant_blob_exists?(variant, verify: false)
      return false unless variant.respond_to?(:image)

      variant_blob = variant.image&.blob
      return false if variant_blob.blank?
      return false if variant_blob.service_name != variant.blob.service_name

      cache_key = self.class.variant_existence_cache_key(variant.blob.id, variant_blob.id)
      cached = Rails.cache.read(cache_key)
      return cached if !verify && (cached == true || cached == false)

      # Publicação concluída já confirmou a derivada. Variantes legadas sem
      # confirmação usam o original enquanto a fila verifica o storage.
      return true if !verify && variant_blob.metadata["public_web_image"]
      return false unless verify

      exists = variant_blob.service.exist?(variant_blob.key)
      if exists
        Rails.cache.write(cache_key, true, expires_in: VARIANT_EXISTING_TTL)
        return true
      end

      cleanup_missing_variant!(variant, variant_blob, cache_key: cache_key)
      Rails.cache.write(cache_key, false, expires_in: VARIANT_MISSING_TTL)
      false
    rescue StandardError => e
      if s3_private_existence_check?(e)
        return true
      end

      Rails.cache.write(cache_key, false, expires_in: VARIANT_MISSING_TTL) if defined?(cache_key) && cache_key.present?
      Rails.logger.warn("[public_cdn_image_url] variant missing blob_id=#{variant&.blob&.id} error=#{e.class}: #{e.message}")
      false
    end

    def cleanup_missing_variant!(variant, variant_blob, cache_key:)
      cleanup_key = "storage/public_cdn_image_url/variant_missing/cleanup/#{variant.blob.id}/#{variant_blob.id}"
      return unless Rails.cache.write(cleanup_key, "1", unless_exist: true, expires_in: VARIANT_CLEANUP_TTL)

      variant_record = find_variant_record(variant)
      Storage::BlobAuditRecorder.record!(
        blob: variant_blob,
        action: "missing_variant_cleaned",
        source: "public_cdn_image_url",
        attachment: variant_record&.image,
        metadata: {
          original_blob_id: variant.blob.id,
          variant_record_id: variant_record&.id,
          variation_digest: variant.variation.digest,
          missing_key: variant_blob.key
        }.compact
      )

      variant_record&.image&.delete
      variant_record&.destroy
      variant_blob.reload
      variant_blob.destroy unless variant_blob.attachments.exists?
      Rails.cache.delete(cache_key)
    rescue StandardError => e
      Rails.logger.warn("[public_cdn_image_url] variant cleanup failed original_blob_id=#{variant&.blob&.id} variant_blob_id=#{variant_blob&.id} error=#{e.class}: #{e.message}")
      nil
    end

    def find_variant_record(variant)
      return unless defined?(ActiveStorage::VariantRecord)

      ActiveStorage::VariantRecord.find_by(
        blob_id: variant.blob.id,
        variation_digest: variant.variation.digest
      )
    end

    def s3_private_existence_check?(error)
      s3_private_existence_check_name?(error.class.name)
    end

    def s3_private_existence_check_name?(error_name)
      error_name.to_s.in?(%w[Aws::S3::Errors::AccessDenied Aws::S3::Errors::Forbidden])
    end

    def representation_path(variant)
      routes = Rails.application.routes.url_helpers
      if options.fetch(:representation_proxy, false) && routes.respond_to?(:rails_blob_representation_proxy_path)
        routes.rails_blob_representation_proxy_path(
          variant.blob.signed_id,
          variant.variation.key,
          variant.filename
        )
      else
        routes.rails_representation_path(variant, only_path: true)
      end
    end

    def transform_failed?(blob)
      return true if self.class.integrity_failed?(blob)

      failures = blob.metadata.to_h.fetch(self.class::TRANSFORM_FAILURE_METADATA_KEY, {}).to_h
      failure = failures[self.class.transform_digest(variant_transformations)]
      return false if failure.blank?

      !s3_private_existence_check_name?(failure["error"])
    end

    def enqueue_variant_processing(blob)
      return unless defined?(Storage::TransformVariantJob)

      queued_key = self.class.transform_cache_key(blob.id, variant_transformations)
      return unless Rails.cache.write(queued_key, "1", unless_exist: true, expires_in: TRANSFORM_ENQUEUE_TTL)

      Storage::TransformVariantJob.perform_later(blob, variant_transformations)
    rescue StandardError => e
      Rails.logger.warn("[public_cdn_image_url] transform enqueue blob_id=#{blob&.id} error=#{e.class}: #{e.message}")
      nil
    end

    def cdn_url_from_source
      candidate_source_urls.each do |candidate|
        value = validated_cdn_url(candidate)
        return value if value.present?
      end

      nil
    end

    def candidate_source_urls
      return [source] if source.is_a?(String)
      return [] unless source.is_a?(Hash)

      keys = variant_requested? ? SMALL_SOURCE_URL_KEYS + SOURCE_URL_KEYS : SOURCE_URL_KEYS
      values = keys.filter_map { |key| hash_value(key).presence }.uniq

      # Sem resize preserva o comportamento original: só o primeiro valor presente.
      variant_requested? ? values : values.first(1)
    end

    def validated_cdn_url(url)
      value = url.to_s.strip
      return if value.blank? || value.start_with?("#<", "data:", "blob:")
      return value if value.start_with?("/") && !value.start_with?("//")

      uri = URI.parse(value)
      return unless uri.is_a?(URI::HTTP)
      host = uri.host.to_s.downcase
      return if blocked_external_image_hosts.include?(host)
      return unless allowed_image_hosts.include?(host)

      uri.path = "/#{uri.path.to_s.sub(%r{\A/+}, "")}" if uri.path.start_with?("//")
      uri.to_s
    rescue URI::InvalidURIError
      nil
    end

    def allowed_image_hosts
      @allowed_image_hosts ||= (
        [
        Storage::PublicPropertyPhoto.public_base_url(tenant: Current.tenant)
        ].filter_map { |url| host_from_url(url) } +
        trusted_external_image_hosts
      ).uniq
    end

    def trusted_external_image_hosts
      env_hosts = ENV.fetch("TRUSTED_EXTERNAL_IMAGE_HOSTS", "").split(",")

      (TRUSTED_EXTERNAL_IMAGE_HOSTS + env_hosts)
        .map { |host| host.to_s.strip.downcase }
        .reject(&:blank?)
        .excluding(*blocked_external_image_hosts)
    end

    def blocked_external_image_hosts
      BLOCKED_EXTERNAL_IMAGE_HOSTS
    end

    def host_from_url(url)
      return if url.blank?

      URI.parse(url.to_s).host&.downcase
    rescue URI::InvalidURIError
      nil
    end

    def active_storage_attachment?(value)
      defined?(ActiveStorage::Attachment) && value.is_a?(ActiveStorage::Attachment)
    end

    def active_storage_blob?(value)
      defined?(ActiveStorage::Blob) && value.is_a?(ActiveStorage::Blob)
    end

    def hash_value(key)
      source[key] if source.is_a?(Hash)
    end
  end
end
