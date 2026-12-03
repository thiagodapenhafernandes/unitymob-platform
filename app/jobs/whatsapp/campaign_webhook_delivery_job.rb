module Whatsapp
  class CampaignWebhookDeliveryJob < ApplicationJob
    queue_as :default
    retry_on WebhookDeliveryJob::DeliveryError, wait: :polynomially_longer, attempts: 5

    def perform(delivery_id, tenant_id:)
      delivery = WhatsappCampaignWebhookDelivery.find_by(id: delivery_id, tenant_id: tenant_id)
      return unless delivery

      delivery.with_lock do
        return if delivery.delivered_at?

        result = WebhookService.deliver(delivery.url, delivery.payload)
        unless result[:success]
          raise WebhookDeliveryJob::DeliveryError, "Webhook de campanha falhou (delivery_id=#{delivery.id}, status=#{result[:status] || '-'})"
        end
        delivery.update!(delivered_at: Time.current)
      end
    end
  end
end
