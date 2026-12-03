module Whatsapp
  class CampaignMessageSender
    def self.call(campaign_message)
      new(campaign_message).call
    end

    def initialize(campaign_message)
      @campaign_message = campaign_message
      @campaign = campaign_message.whatsapp_campaign
      @lead = campaign_message.lead
      @recipient = campaign_message.whatsapp_campaign_recipient
    end

    def call
      if unsubscribed_contact?
        campaign_message.mark_cancelled!("Contato descadastrado para campanhas deste número.")
        return
      end

      if attendance_in_progress?
        campaign_message.mark_cancelled!("Atendimento em curso com este contato: o menu só volta depois de finalizado.")
        return
      end

      campaign_message.queue!
      conversation = find_or_create_conversation!
      template = campaign.whatsapp_template
      body = template.render_body(template_values)
      outbound = conversation.messages.create!(
        direction: "outbound",
        msg_type: "template",
        template_name: template.name,
        body: body,
        status: "pending"
      )
      conversation.touch_last_message!(outbound)

      result = client.send_template(
        to: campaign_message.phone_number,
        name: template.name,
        language: template.language.presence || "pt_BR",
        components: template_components
      )

      if result[:ok]
        finalize_accepted!(outbound, result)
      else
        outbound.update!(status: "failed", error_message: result[:error].to_s.truncate(250))
        campaign_message.mark_failed!(result[:error], source: :local)
        schedule_retry_if_needed
        pause_campaign_for_template_error!(result[:error])
        pause_campaign_for_auth_error!(result)
      end
    rescue => e
      # Só chega aqui em falha ANTES do aceite da Meta (o pós-aceite é isolado
      # em finalize_accepted!), então marcar failed + retry não duplica envio.
      campaign_message.mark_failed!(e.message, source: :local)
      schedule_retry_if_needed
      Rails.logger.warn("[whatsapp campaign sender] message=#{campaign_message&.id} #{e.class}: #{e.message}")
    end

    private

    attr_reader :campaign_message, :campaign, :lead, :recipient

    # Códigos de auth da Graph API: 190 (token expirado/revogado) e 102 (sessão).
    AUTH_ERROR_CODES = [190, 102].freeze

    # Pós-aceite da Meta: o envio JÁ aconteceu (temos wa_message_id), então
    # falha local aqui NUNCA pode marcar failed nem agendar reenvio — seria
    # dupla entrega. Persiste o aceite com retry local e apenas loga o resto.
    def finalize_accepted!(outbound, result)
      persist_acceptance!(outbound, result)
      log_outbound_activity(outbound)
    rescue => e
      Rails.logger.error(
        "[whatsapp campaign sender] falha pós-aceite (mensagem enviada, aceite pode não ter sido persistido) " \
        "message=#{campaign_message&.id} wa_message_id=#{result[:message_id]} #{e.class}: #{e.message}"
      )
    end

    def persist_acceptance!(outbound, result)
      attempts = 0
      begin
        campaign_message.class.transaction do
          outbound.update!(status: "sent", wa_message_id: result[:message_id], sent_at: Time.current, error_message: nil)
          campaign_message.mark_sent!(message_id: result[:message_id], whatsapp_message: outbound)
          CampaignAcceptedWebhook.call(campaign_message, outbound)
        end
      rescue ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished
        attempts += 1
        raise if attempts >= 3

        sleep(0.5 * attempts)
        retry
      end
    end

    # Menu de fluxo de resposta não é reenviado enquanto houver atendimento aberto no número.
    def attendance_in_progress?
      return false unless campaign.tenant.whatsapp_response_flows.exists?(whatsapp_template_id: campaign.whatsapp_template_id)

      conversation = WhatsappConversation.contact_scope(tenant: campaign.tenant, sender_number: campaign.sender_number).find_by(contact_phone: campaign_message.phone_number)
      conversation&.open_attendance.present?
    end

    def unsubscribed_contact?
      WhatsappCampaignUnsubscribe.active_for?(
        sender_number: campaign.sender_number,
        phone: campaign_message.phone_number
      )
    end

    def pause_campaign_for_template_error!(error)
      text = error.to_s
      return unless text.include?("132015") || text.downcase.include?("template is temporarily unavailable")

      campaign.pause_for_template_error!("Template indisponível na Meta: #{text}")
    end

    # Token expirado/revogado invalida a campanha inteira: pausa em vez de
    # queimar a fila com milhares de falhas contra a mesma credencial.
    def pause_campaign_for_auth_error!(result)
      return unless auth_error_result?(result)

      detail = result[:error].to_s.truncate(300).presence || "credencial recusada pela Meta"
      campaign.pause_for_auth_error!("Falha de autenticação com a Meta (token expirado ou revogado — reconecte a integração): #{detail}")
    end

    def auth_error_result?(result)
      # Atenção: a Cloud API devolve type=OAuthException para MUITOS erros que
      # não são de token (131026, 132xxx...), então o type sozinho não serve —
      # só código 190/102 ou HTTP 401 indicam credencial inválida de fato.
      meta_error = result[:meta_error].is_a?(Hash) ? result[:meta_error] : {}
      return true if meta_error[:code].present? && AUTH_ERROR_CODES.include?(meta_error[:code].to_i)

      result[:status].to_i == 401
    end

    def schedule_retry_if_needed
      campaign_message.reload
      return if campaign_message.next_retry_at.blank?
      return if campaign_message.retry_count.to_i >= 3

      Whatsapp::CampaignMessageRetryJob
        .set(wait_until: campaign_message.next_retry_at)
        .perform_later(campaign_message.id, tenant_id: campaign_message.tenant_id)
    end

    def find_or_create_conversation!
      conversation = WhatsappConversation.contact_scope(tenant: campaign.tenant, sender_number: campaign.sender_number).find_or_initialize_by(contact_phone: campaign_message.phone_number)
      conversation.lead ||= lead if lead
      conversation.contact_name ||= recipient&.display_name || lead&.display_name || campaign_message.phone_number
      conversation.status = "open"
      conversation.save!
      conversation
    end

    def log_outbound_activity(outbound)
      return unless lead

      LeadActivity.log!(
        lead: lead,
        kind: "whatsapp_out",
        metadata: { body: outbound.preview, by: "Disparo WhatsApp", whatsapp_campaign_id: campaign.id }
      )
    end

    def template_values
      vars = campaign_message.template_variables.to_h
      keys = vars.keys.sort_by { |key| key.to_s.to_i }
      keys.map { |key| vars[key].to_s }
    end

    def template_components
      vars = campaign_message.template_variables.to_h
      result = Whatsapp::TemplateMessageComponents.call(template: campaign.whatsapp_template, variables: vars, client: client)
      raise ArgumentError, result.error unless result.ok?

      result.components
    end

    def client
      @client ||= Whatsapp::CloudClient.new(campaign.sender_number)
    end
  end
end
