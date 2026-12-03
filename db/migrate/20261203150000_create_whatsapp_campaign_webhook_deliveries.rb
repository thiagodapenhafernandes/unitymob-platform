class CreateWhatsappCampaignWebhookDeliveries < ActiveRecord::Migration[7.1]
  def change
    create_table :whatsapp_campaign_webhook_deliveries do |t|
      t.references :tenant, null: false, foreign_key: { on_delete: :cascade }
      t.references :whatsapp_campaign_message, null: false, foreign_key: { on_delete: :cascade }, index: { name: "idx_campaign_webhooks_message" }
      t.references :webhook_setting, null: false, foreign_key: { on_delete: :cascade }
      t.string :url, null: false
      t.jsonb :payload, null: false, default: {}
      t.datetime :delivered_at
      t.timestamps
    end
    add_index :whatsapp_campaign_webhook_deliveries, [:whatsapp_campaign_message_id, :webhook_setting_id], unique: true, name: "idx_campaign_webhooks_unique_destination"
  end
end
