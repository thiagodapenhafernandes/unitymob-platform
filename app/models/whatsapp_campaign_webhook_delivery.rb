class WhatsappCampaignWebhookDelivery < ApplicationRecord
  include TenantScoped

  belongs_to :whatsapp_campaign_message
  belongs_to :webhook_setting

  validates :url, presence: true
  validate :same_tenant

  after_create_commit :enqueue_delivery

  def enqueue_delivery
    Whatsapp::CampaignWebhookDeliveryJob.perform_later(id, tenant_id: tenant_id)
  end

  private

  def same_tenant
    unless [whatsapp_campaign_message&.tenant_id, webhook_setting&.tenant_id].all? { |id| id == tenant_id }
      errors.add(:base, "Mensagem e webhook devem pertencer à mesma conta")
    end
  end
end
