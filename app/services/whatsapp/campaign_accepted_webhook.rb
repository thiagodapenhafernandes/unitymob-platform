module Whatsapp
  class CampaignAcceptedWebhook
    EVENT = "whatsapp_campaign_accepted".freeze
    SOURCE = "Disparo de WhatsApp".freeze

    def self.call(message, outbound)
      campaign = message.whatsapp_campaign
      tenant = campaign.tenant
      return unless outbound.wa_message_id.present? && outbound.sent_at.present?
      return unless message.tenant_id == tenant.id && outbound.tenant_id == tenant.id
      return if message.lead && message.lead.tenant_id != tenant.id
      return if message.whatsapp_campaign_recipient && message.whatsapp_campaign_recipient.tenant_id != tenant.id

      tenant.webhook_settings.active.find_each do |setting|
        next unless setting.delivers_event?(EVENT) && setting.active?

        WhatsappCampaignWebhookDelivery.create_or_find_by!(
          tenant: tenant, whatsapp_campaign_message: message, webhook_setting: setting
        ) do |delivery|
          delivery.url = setting.whatsapp_webhook_url.presence || setting.webhook_url
          delivery.payload = payload(message, outbound)
        end
      end
    end

    def self.payload(message, outbound)
      campaign = message.whatsapp_campaign
      recipient = message.whatsapp_campaign_recipient
      lead = message.lead
      data = {
        id: lead&.id, name: lead&.display_name.presence || recipient&.display_name,
        email: lead&.display_email.presence || recipient&.display_email,
        phone: message.phone_number, origin: SOURCE,
        campaign_id: campaign.id, campaign_name: campaign.name,
        campaign_message_id: message.id, recipient_id: recipient&.id,
        message: outbound.body, meta_message_id: outbound.wa_message_id,
        accepted_at: outbound.sent_at&.iso8601
      }
      event_id = "whatsapp_campaign_accepted:#{campaign.tenant_id}:#{message.id}"
      WebhookService.build_payload(EVENT, data, tenant: campaign.tenant).merge(
        event_id: event_id, transaction_id: event_id,
        timestamp: outbound.sent_at.iso8601, event_timestamp: outbound.sent_at.to_i,
        source: { name: SOURCE }
      )
    end
  end
end
