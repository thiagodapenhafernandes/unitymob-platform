namespace :whatsapp do
  desc "Reenfileira webhooks de campanhas pendentes da conta TENANT_ID (sem reenviar WhatsApp)"
  task retry_campaign_webhooks: :environment do
    tenant = Tenant.find(ENV.fetch("TENANT_ID"))
    WhatsappCampaignWebhookDelivery.where(tenant_id: tenant.id, delivered_at: nil).find_each(&:enqueue_delivery)
  end
end
