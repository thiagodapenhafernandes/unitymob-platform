module Storage
  # Aquece variants das fotos públicas fora do request, para que o render
  # nunca precise enfileirar centenas de TransformVariantJob de uma vez
  # (tempestade vista no log: 319 enqueues numa home fria).
  # Roda por agendamento; idempotente: só enfileira o que ainda não foi
  # processado e marca o blob em cache para não repetir na próxima varredura.
  class WarmPublicVariantsJob < ApplicationJob
    queue_as :media

    # Os presets da galeria são compartilhados com o publicador.
    SETS = [
      *Storage::PublicImageVariants::CARD,
      { resize_to_limit: [1920, 1080], format: :webp },
      { resize_to_limit: [1440, 810], format: :webp },
      { resize_to_limit: [900, 1600], format: :webp },
      *Storage::PublicImageVariants::GALLERY,
      { resize_to_limit: [1440, 360] },
      { resize_to_limit: [768, 845] },
      { resize_to_limit: [640, 1138], format: :webp },
      { resize_to_fill: [720, 860], format: :webp },
      { resize_to_fill: [560, 640], format: :webp }
    ].freeze

    MAX_BLOBS = 300
    # Teto de jobs por varredura: o ImageMagick satura a CPU do servidor (web, banco
    # e fila dividem 4 núcleos). Lotes pequenos e frequentes evitam a rajada de
    # ~2.500 jobs que deixou a home em 9 s; o que sobra entra na próxima varredura.
    MAX_ENQUEUE_PER_RUN = 300
    RECENT_WINDOW = 30.days
    SWEEP_DEDUP_TTL = 20.hours

    def perform
      enqueued = 0
      candidate_blobs.each do |blob|
        break if enqueued >= MAX_ENQUEUE_PER_RUN
        next unless blob.variable?
        next if Storage::PublicCdnImageUrl.integrity_failed?(blob)
        SETS.each do |transformations|
          break if enqueued >= MAX_ENQUEUE_PER_RUN

          variant = blob.variant(**transformations)
          next if variant_processed?(variant) && !publication_pending?(variant, transformations)
          next unless sweep_claim(blob.id, transformations)

          Storage::TransformVariantJob.perform_later(blob, transformations)
          enqueued += 1
        end
      end
      Rails.logger.info("[warm_public_variants] enfileirados=#{enqueued}")
      enqueued
    end

    private

    def candidate_blobs
      habitation_ids = Habitation.active
        .where("habitations.updated_at > ?", RECENT_WINDOW.ago)
        .order(updated_at: :desc)
        .limit(MAX_BLOBS)
        .pluck(:id)
      return [] if habitation_ids.empty?

      ActiveStorage::Attachment
        .where(record_type: Habitation.polymorphic_name, record_id: habitation_ids, name: "photos")
        .includes(:blob)
        .order(:record_id, :id)
        .limit(MAX_BLOBS * 3)
        .filter_map(&:blob)
        .uniq(&:id)
        .first(MAX_BLOBS)
    end

    def variant_processed?(variant)
      variant.respond_to?(:processed?, true) && variant.send(:processed?)
    end

    def publication_pending?(variant, transformations)
      return false unless Storage::PublicImageVariants.publishable?(transformations)
      return false if variant.image.blob.metadata["public_web_image"]

      @publication_tenants ||= {}
      tenant = @publication_tenants.fetch(variant.blob.id) do
        attachment = variant.blob.attachments.find { |item| item.record_type == "Habitation" && item.name == "photos" && item.record.present? }
        @publication_tenants[variant.blob.id] = attachment&.record&.tenant
      end
      tenant.present? && Storage::PublicPropertyPhoto.public_photos_enabled?(tenant: tenant)
    end

    def sweep_claim(blob_id, transformations)
      digest = ActiveStorage::Variation.wrap(transformations).key
      Rails.cache.write("warm-public-variants/#{blob_id}/#{digest}", "1", unless_exist: true, expires_in: SWEEP_DEDUP_TTL)
    end
  end
end
