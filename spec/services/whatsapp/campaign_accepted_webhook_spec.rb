require "rails_helper"

RSpec.describe Whatsapp::CampaignAcceptedWebhook do
  include ActiveJob::TestHelper

  let(:admin) { create(:admin_user, :admin) }
  let(:tenant) { admin.tenant }
  let(:template) { WhatsappTemplate.create!(tenant: tenant, name: "accepted_campaign", language: "pt_BR", status: "APPROVED", body: "Olá {{1}}!") }
  let(:campaign) { WhatsappCampaign.create!(tenant: tenant, name: "Campanha de aluguel", whatsapp_template: template, created_by: admin, status: "processing") }
  let(:recipient) { campaign.campaign_recipients.create!(name: "Maria", email: "maria@example.test", phone_number: "5547999990000", source: "spreadsheet") }
  let(:message) { campaign.campaign_messages.create!(whatsapp_campaign_recipient: recipient, phone_number: recipient.phone_number, status: "pending", template_variables: { "1" => "Maria" }) }
  let(:setting) { tenant.webhook_settings.create!(enabled: true, webhook_url: "https://example.test/campaign", subscribed_events: [described_class::EVENT], form_delivery_scope: "forms") }
  let(:outbound) do
    conversation = WhatsappConversation.create!(tenant: tenant, contact_phone: recipient.phone_number)
    conversation.messages.create!(tenant: tenant, direction: "outbound", msg_type: "template", body: "Olá Maria!", status: "sent", wa_message_id: "wamid.accepted", sent_at: Time.current)
  end

  before { allow(Whatsapp::CampaignWebhookDeliveryJob).to receive(:perform_later) }

  it "captures the rendered message and contact without creating a CRM lead, independently of form filters" do
    setting
    expect { described_class.call(message, outbound) }.not_to change(Lead, :count)
    delivery = WhatsappCampaignWebhookDelivery.sole
    expect(delivery.tenant).to eq(tenant)
    expect(delivery.payload).to include("event_name" => described_class::EVENT)
    expect(delivery.payload).not_to have_key("lead_id")
    expect(delivery.payload["source"]).to eq("name" => "Disparo de WhatsApp")
    expect(delivery.payload["data"]).to include("name" => "Maria", "email" => "maria@example.test", "phone" => recipient.phone_number,
      "origin" => "Disparo de WhatsApp", "campaign_name" => campaign.name, "message" => "Olá Maria!", "meta_message_id" => "wamid.accepted")
    expect(delivery.payload["user_data"]).not_to have_key("external_id")
  end

  it "creates one persistent delivery per destination and preserves its payload on repeated calls" do
    setting
    described_class.call(message, outbound)
    first = WhatsappCampaignWebhookDelivery.sole
    expect { described_class.call(message, outbound) }.not_to change(WhatsappCampaignWebhookDelivery, :count)
    expect(first.reload.payload["event_id"]).to eq("whatsapp_campaign_accepted:#{tenant.id}:#{message.id}")
  end

  it "exports the existing lead identity without changing its historical source" do
    setting
    lead = create(:lead, tenant: tenant, name: "Joana", email: "joana@example.test", phone: recipient.phone_number, origin: "site")
    message.update!(lead: lead)
    described_class.call(message, outbound)
    delivery = WhatsappCampaignWebhookDelivery.sole
    expect(delivery.payload).to include("lead_id" => lead.id.to_s)
    expect(delivery.payload["data"]).to include("name" => "Joana", "email" => "joana@example.test", "origin" => "Disparo de WhatsApp")
    expect(lead.reload.origin).to eq("site")
  end

  it "rejects cross-account contacts and preserves independent destinations" do
    setting
    second = tenant.webhook_settings.create!(enabled: true, webhook_url: "https://example.test/second", subscribed_events: [described_class::EVENT])
    described_class.call(message, outbound)
    expect(WhatsappCampaignWebhookDelivery.where(tenant: tenant).pluck(:webhook_setting_id)).to contain_exactly(setting.id, second.id)
    other = Tenant.create!(name: "Outra conta", slug: "other-#{SecureRandom.hex(5)}")
    other_lead = create(:lead, tenant: other)
    message.update_column(:lead_id, other_lead.id)
    message.reload
    expect { described_class.call(message, outbound) }.not_to change(WhatsappCampaignWebhookDelivery, :count)
  end

  it "does not send to disabled, unsubscribed or other account settings" do
    setting.update!(enabled: false)
    tenant.webhook_settings.create!(enabled: true, webhook_url: "https://example.test/form")
    other = Tenant.create!(name: "Outra conta", slug: "other-#{SecureRandom.hex(5)}")
    other.webhook_settings.create!(enabled: true, webhook_url: "https://example.test/other", subscribed_events: [described_class::EVENT])
    expect { described_class.call(message, outbound) }.not_to change(WhatsappCampaignWebhookDelivery, :count)
  end

  it "only captures an accepted message and uses the configured alternative destination" do
    setting.update!(whatsapp_webhook_url: "https://example.test/alternative")
    outbound.update!(wa_message_id: nil)
    expect { described_class.call(message, outbound) }.not_to change(WhatsappCampaignWebhookDelivery, :count)
    outbound.update!(wa_message_id: "wamid.accepted")
    described_class.call(message, outbound)
    expect(WhatsappCampaignWebhookDelivery.sole.url).to eq("https://example.test/alternative")
  end

  it "runs after Meta acceptance and never turns webhook enqueue errors into a WhatsApp resend" do
    setting
    create(:whatsapp_business_integration, connected_by_admin_user: admin, tenant: tenant)
    client = instance_double(Whatsapp::CloudClient)
    allow(Whatsapp::CloudClient).to receive(:new).and_return(client)
    allow(client).to receive(:send_template).and_return(ok: true, message_id: "wamid.sender")
    allow(Whatsapp::CampaignWebhookDeliveryJob).to receive(:perform_later).and_raise(StandardError, "queue unavailable")
    Whatsapp::CampaignMessageSender.call(message)
    expect(message.reload).to be_sent
    expect(message.whatsapp_message.body).to eq("Olá Maria!")
    expect(WhatsappCampaignWebhookDelivery.sole).to have_attributes(delivered_at: nil)
    expect(client).to have_received(:send_template).once
  end

  it "does not create a webhook when Meta rejects the send" do
    setting
    create(:whatsapp_business_integration, connected_by_admin_user: admin, tenant: tenant)
    client = instance_double(Whatsapp::CloudClient)
    allow(Whatsapp::CloudClient).to receive(:new).and_return(client)
    allow(client).to receive(:send_template).and_return(ok: false, error: "rejected")
    expect { Whatsapp::CampaignMessageSender.call(message) }.not_to change(WhatsappCampaignWebhookDelivery, :count)
    expect(message.reload).to be_failed
  end

  it "retries the webhook with a stable payload and skips completed deliveries or a mismatched tenant" do
    setting
    described_class.call(message, outbound)
    delivery = WhatsappCampaignWebhookDelivery.sole
    allow(WebhookService).to receive(:deliver).and_return({ success: false, status: 503 }, { success: true, status: 200 })
    job = Whatsapp::CampaignWebhookDeliveryJob.new
    expect { job.perform(delivery.id, tenant_id: tenant.id) }.to raise_error(WebhookDeliveryJob::DeliveryError)
    expect(delivery.reload.delivered_at).to be_nil
    job.perform(delivery.id, tenant_id: tenant.id)
    expect(delivery.reload.delivered_at).to be_present
    job.perform(delivery.id, tenant_id: tenant.id)
    job.perform(delivery.id, tenant_id: Tenant.create!(name: "Outra conta", slug: "other-#{SecureRandom.hex(5)}").id)
    expect(WebhookService).to have_received(:deliver).with(delivery.url, delivery.payload).twice
  end
end
