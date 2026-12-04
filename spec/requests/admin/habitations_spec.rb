require "rails_helper"
require "tempfile"

RSpec.describe "Admin::Habitations", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  let(:admin) { create(:admin_user, :admin, email: "admin-#{SecureRandom.hex(8)}@salute.test") }
  let(:turbo_frame_headers) { { "Turbo-Frame" => "admin_habitations_filter_inspector" } }

  def default_agent_profile
    Tenant.default.profiles.find_by!(key: "agent").tap do |profile|
      profile.update!(permissions: Profile.default_permissions_for("Corretor"))
    end
  end

  def default_administrative_profiles
    internal_management_profile = Tenant.default.profiles.vertical.find_by!(name: Profile::INTERNAL_MANAGEMENT_PROFILE_NAME).tap do |profile|
      profile.update!(permissions: Profile.default_permissions_for("Administrativo"))
    end
    administrative_profile = Tenant.default.profiles.find_by!(key: "administrativo").tap do |profile|
      profile.update!(permissions: Profile.default_permissions_for("Administrativo"))
    end

    [internal_management_profile, administrative_profile]
  end

  before do
    ActionController::Base.allow_forgery_protection = false
    host! "localhost"
    sign_in admin
  end

  it "disponibiliza infraestrutura do empreendimento para preencher a unidade no formulário" do
    development = create(:habitation, tenant: admin.tenant, tipo: "Empreendimento", nome_empreendimento: "Residencial Infraestrutura", infra_estrutura: ["Elevador", "Lazer exclusivo do empreendimento"])
    foreign = create(:habitation, tenant: Tenant.create!(name: "Outra conta infraestrutura", slug: "other-infrastructure"), tipo: "Empreendimento", nome_empreendimento: "Residencial Outra Conta", infra_estrutura: ["Lazer de outra conta"])

    get new_admin_habitation_path(habitation: { registration_profile: "apartamentos" })

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    lookup = JSON.parse(doc.at_css('[data-habitation-form-developments-value]')['data-habitation-form-developments-value'])
    expect(lookup.fetch(development.codigo).fetch("infra_estrutura")).to match_array(development.caracteristicas_predio)
    expect(lookup).not_to have_key(foreign.codigo)
    values = doc.css('#infra-checkbox-list input[type="checkbox"]').map { |input| input['value'] }
    expect(values).to include("Lazer exclusivo do empreendimento")
    expect(values).not_to include("Lazer de outra conta")
  end

  it "responde JSON invalido do catalogo com erro controlado" do
    get admin_habitations_path(format: :json)

    expect(response).to have_http_status(:not_acceptable)
    expect(JSON.parse(response.body)).to include("error" => "O catálogo administrativo não possui resposta JSON para esta rota.")
  end

  it "responde Accept JSON do catalogo com erro controlado" do
    get admin_habitations_path, headers: { "Accept" => "application/json" }

    expect(response).to have_http_status(:not_acceptable)
    expect(JSON.parse(response.body)).to include("error" => "O catálogo administrativo não possui resposta JSON para esta rota.")
  end

  it "exibe de/para no resumo do imóvel quando o preço de venda foi reduzido" do
    habitation = create(
      :habitation,
      codigo: "DISC-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento com valor reduzido",
      valor_venda_cents: 3_950_000_00,
      valor_venda_anterior_cents: 4_200_000_00
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Apartamento com valor reduzido")
    expect(response.body).to include("De")
    expect(response.body).to include("R$ 4.200.000,00")
    expect(response.body).to include("R$ 3.950.000,00")
    expect(response.body).to include("abaixo do valor anterior")
  end

  it "exibe de/para no resumo do imóvel quando o preço de locação foi reduzido" do
    habitation = create(
      :habitation,
      codigo: "RENT-DISC-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento com aluguel reduzido",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 8_000_00,
      valor_locacao_anterior_cents: 10_000_00
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Apartamento com aluguel reduzido")
    expect(response.body).to include("R$ 10.000,00")
    expect(response.body).to include("R$ 8.000,00/mês")
    expect(response.body).to include("Locação com preço reduzido")
  end

  it "prioriza o aluguel atual no topo quando o total mensal salvo está defasado" do
    habitation = create(
      :habitation,
      codigo: "RENT-TOTAL-STALE-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento com aluguel atualizado",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 16_000_00,
      valor_condominio_cents: 100,
      valor_iptu_cents: 100,
      valor_total_aluguel_cents: 13_000_00
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    price_card = html.at_css(".ax-property-show-price")
    values_section = html.css(".ax-property-record-section").find do |section|
      section.at_css(".ax-property-record-section__head")&.text&.include?("Valores")
    end

    expect(price_card&.text).to include("R$ 16.000,00/mês")
    expect(price_card&.text).not_to include("R$ 13.000,00")
    expect(values_section&.text).not_to include("Total aluguel")
    expect(values_section&.text).not_to include("R$ 13.000,00")
  end

  it "exibe o box da vaga na estrutura do detalhe do imóvel" do
    habitation = create(
      :habitation,
      codigo: "BOX-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento com box identificado",
      tipo_vaga: "Privativa",
      numero_box: "G-12"
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Tipo de vaga")
    expect(response.body).to include("Privativa")
    expect(response.body).to include(">Box<")
    expect(response.body).to include("G-12")
    expect(response.body).not_to include("Box garagem")
  end

  it "permite duplicar um imóvel criando novo código e mantendo a cópia fora de publicação" do
    habitation = create(
      :habitation,
      codigo: "REQ-DUP-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento para duplicar",
      exibir_no_site_flag: true,
      publicar_chaves_na_mao: true,
      codigo_dwv: "DWV-REQ",
      imovel_dwv: "Sim"
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Duplicar")
    expect(response.body).to include(duplicate_admin_habitation_path(habitation.id))

    expect do
      post duplicate_admin_habitation_path(habitation)
    end.to change(Habitation, :count).by(1)

    duplicate = Habitation.order(:created_at).last
    expect(response).to redirect_to(edit_admin_habitation_path(duplicate))
    expect(duplicate.codigo).to be_present
    expect(duplicate.codigo).not_to eq(habitation.codigo)
    expect(duplicate.titulo_anuncio).to eq("Apartamento para duplicar")
    expect(duplicate.exibir_no_site_flag).to be(false)
    expect(duplicate.publicar_chaves_na_mao).to be(false)
    expect(duplicate.codigo_dwv).to be_nil
    expect(duplicate.imovel_dwv).to be_nil
  end

  it "usa empreendimento e unidade no subtítulo do topo do detalhe" do
    habitation = create(
      :habitation,
      codigo: "HERO-#{SecureRandom.hex(6)}",
      categoria: "Apartamento",
      titulo_anuncio: "Apartamento no empreendimento",
      nome_empreendimento: "Residencial Vista",
      endereco: "Rua do Endereço",
      numero: "123"
    )
    habitation.address.update!(complemento: "3101")

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    hero_subtitle = Nokogiri::HTML(response.body).at_css(".ax-property-show-hero__title p")&.text.to_s
    expect(hero_subtitle).to include("Residencial Vista")
    expect(hero_subtitle).to include("Apto. 3101")
    expect(hero_subtitle).not_to include("Rua do Endereço")
  end

  it "não exibe chips de filtros quando selects múltiplos enviam apenas valores vazios" do
    get admin_habitations_path(
      ownership: "all",
      status: ["", "Todos"],
      categoria: [""],
      bairro_comercial: [""],
      situacao: [""],
      empreendimento_codigo: [""],
      corretor_id: [""]
    )

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)

    expect(html.css(".habitations-active-filter-chips").text.squish).to be_blank
    expect(html.css(".habitations-workspace-heading__scope").map { |node| node.text.squish }).not_to include("Filtros ativos")
  end

  it "mantém box, condomínio e IPTU fixos no detalhe mesmo sem valores" do
    habitation = create(
      :habitation,
      codigo: "FIXOS-#{SecureRandom.hex(6)}",
      valor_condominio_cents: 0,
      valor_iptu_cents: 0,
      numero_box: nil
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    page_text = Nokogiri::HTML(response.body).text
    expect(page_text).to include("Box")
    expect(page_text).to include("Condomínio")
    expect(page_text).to include("IPTU")
    expect(page_text).to include("Não informado")
  end

  it "exibe administração de locação no painel de valores para imóveis de locação" do
    habitation = create(
      :habitation,
      codigo: "ADM-LOC-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento com administração de locação",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 6_700_00,
      rental_management_flag: true
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    values_section = html.css(".ax-property-record-section").find do |section|
      section.at_css(".ax-property-record-section__head")&.text&.include?("Valores")
    end

    expect(values_section&.text).to include("Administração de locação")
    expect(values_section&.text).to include("Sim")
  end

  it "exibe administração de locação como Não para locação sem administração e oculta em venda" do
    rental = create(
      :habitation,
      codigo: "ADM-LOC-NAO-#{SecureRandom.hex(6)}",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 6_700_00,
      rental_management_flag: false
    )
    sale = create(
      :habitation,
      codigo: "ADM-VENDA-#{SecureRandom.hex(6)}",
      status: "Venda",
      valor_venda_cents: 900_000_00,
      valor_locacao_cents: 0,
      rental_management_flag: false
    )

    get admin_habitation_path(rental)
    expect(response).to have_http_status(:ok)
    rental_values_section = Nokogiri::HTML(response.body).css(".ax-property-record-section").find do |section|
      section.at_css(".ax-property-record-section__head")&.text&.include?("Valores")
    end
    expect(rental_values_section&.text).to include("Administração de locação")
    expect(rental_values_section&.text).to include("Não")

    get admin_habitation_path(sale)
    expect(response).to have_http_status(:ok)
    sale_values_section = Nokogiri::HTML(response.body).css(".ax-property-record-section").find do |section|
      section.at_css(".ax-property-record-section__head")&.text&.include?("Valores")
    end
    expect(sale_values_section&.text).not_to include("Administração de locação")
  end

  it "separa características internas da infraestrutura no detalhe" do
    habitation = create(
      :habitation,
      codigo: "CARACT-#{SecureRandom.hex(6)}",
      caracteristicas: ["Sacada fechada"],
      infra_estrutura: ["Piscina coletiva"]
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    internal_panel = html.css(".ax-operational-panel").find { |panel| panel.text.include?("Características internas") }
    infrastructure_panel = html.css(".ax-operational-panel").find { |panel| panel.text.include?("Diferenciais e infraestrutura") }

    expect(internal_panel&.text).to include("Sacada fechada")
    expect(internal_panel&.text).not_to include("Piscina coletiva")
    expect(infrastructure_panel&.text).to include("Piscina coletiva")
    expect(infrastructure_panel&.text).not_to include("Sacada fechada")
  end

  it "exibe parcelamento e quantidade de parcelas no painel de valores" do
    habitation = create(
      :habitation,
      codigo: "PARC-SHOW-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento com parcelamento",
      aceita_financiamento_flag: true,
      aceita_parcelamento_flag: true,
      numero_prestacoes: 24
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Aceita parcelamento")
    expect(response.body).to include("24x")
    expect(response.body).not_to include("Aceita financiamento")
  end

  it "exibe campos de parcelamento no cadastro administrativo" do
    habitation = create(:habitation, codigo: "PARC-FORM-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Aceita parcelamento")
    expect(response.body).to include("Qtd. parcelas")
    expect(response.body).to include("habitation_aceita_parcelamento_flag")
    expect(response.body).to include("habitation_numero_prestacoes")
    expect(response.body).to include("Compartilhar")
    expect(response.body).to include("data-controller=\"broker-share ax-dropdown\"")
  end

  it "renderiza progresso e editores ricos sem geometria inline" do
    habitation = create(:habitation, codigo: "FORM-COMPONENTS-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    progress = html.at_css("progress.ax-progress__bar[data-habitation-form-progress-bar]")
    rich_texts = html.css("trix-editor.ax-rich-text-control")

    expect(progress).to be_present
    expect(progress["max"]).to eq("100")
    expect(progress["style"]).to be_nil
    expect(rich_texts.size).to eq(3)
    expect(rich_texts).to all(satisfy { |editor| editor["style"].nil? })
    expect(rich_texts.count { |editor| editor["class"].split.include?("ax-rich-text-control--lg") }).to eq(1)
  end

  it "renderiza os contextos reativos ativos organizados em painéis" do
    habitation = create(
      :habitation,
      codigo: "REACTIVE-FORM-#{SecureRandom.hex(6)}",
      aceita_parcelamento_flag: true,
      numero_prestacoes: 24,
      home_corporate_flag: true,
      home_corporate_position: 3,
      status: "Vendido terceiros",
      valor_vendido_terceiros_cents: 850_000_00,
      key_location: "Portaria",
      vagas_qtd: 2,
      tipo_vaga: "Privativa",
      numero_box: "G-12"
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)

    html = Nokogiri::HTML(response.body)
    active_fields = %w[
      habitation_numero_prestacoes
      habitation_home_corporate_position
      habitation_senha_portaria
      habitation_tipo_vaga
      habitation_numero_box
    ]

    active_fields.each do |field_id|
      field = html.at_css("##{field_id}")
      panel = field&.ancestors&.find { |ancestor| ancestor["data-conditional-reveal-target"] == "panel" || ancestor["data-habitation-form-target"].to_s.end_with?("StatusPanel") }

      expect(field).to be_present
      expect(field.key?("disabled")).to be(false)
      if field_id.in?(%w[habitation_tipo_vaga habitation_numero_box])
        expect(panel).to be_nil
      else
        expect(panel).to be_present
        expect(panel.key?("hidden")).to be(false)
      end
    end

    closed_value = html.at_css('input[type="hidden"][name="habitation[valor_vendido_terceiros_formatted]"]')
    expect(closed_value).to be_present
    expect(closed_value["value"]).to eq("R$ 850.000,00")
    expect(html.at_css("#statusNegotiationModal")).to be_present
    expect(html.text).to include("Valor de venda:")
    expect(html.text).to include("Motivo:")
    expect(html.text).not_to include("Valor comercializado (venda)")
  end

  it "salva motivo de suspensão enviado pelo popup e registra no histórico" do
    habitation = create(:habitation, codigo: "STATUS-SUSP-#{SecureRandom.hex(6)}", status: "Venda")

    patch admin_habitation_path(habitation), params: {
      save_navigation: "exit",
      habitation: {
        status: "Suspenso",
        motivo_suspensao: "Proprietário pausou a negociação"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload).to have_attributes(
      status: "Suspenso",
      motivo_suspensao: "Proprietário pausou a negociação",
      exibir_no_site_flag: false
    )

    log = HabitationAuditLog.where(habitation_id: habitation.id, action: "unpublished").recent.first
    expect(log.changed_fields).to include("status", "motivo_suspensao", "exibir_no_site_flag")
  end

  it "registra alerta quando locação recente sai de pauta em menos de 30 dias" do
    habitation = create(
      :habitation,
      codigo: "SHORT-RENT-#{SecureRandom.hex(6)}",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 4_500_00,
      data_cadastro_crm: 12.days.ago
    )

    patch admin_habitation_path(habitation), params: {
      save_navigation: "exit",
      habitation: {
        status: "Alugado imobiliária",
        valor_alugado_terceiros_formatted: "R$ 4.100,00"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(flash[:notice]).to include("Alerta registrado: locação encerrada em menos de 30 dias.")

    alert = HabitationAuditLog.where(habitation_id: habitation.id, action: "rental_short_cycle_alert").recent.first
    expect(alert).to be_present
    expect(alert.title).to include("alerta de locação encerrada em menos de 30 dias")
    expect(alert.changed_fields).to include("status", "rental_short_cycle_alert")
    expect(alert.metadata).to include(
      "previous_status" => "Aluguel",
      "new_status" => "Alugado imobiliária",
      "days_in_market" => 12,
      "alert_reason" => "Locação saiu de pauta em menos de 30 dias"
    )
  end

  it "não registra alerta de ciclo curto para locação antiga" do
    habitation = create(
      :habitation,
      codigo: "OLD-RENT-#{SecureRandom.hex(6)}",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 4_500_00,
      data_cadastro_crm: 31.days.ago
    )

    patch admin_habitation_path(habitation), params: {
      save_navigation: "exit",
      habitation: {
        status: "Alugado imobiliária",
        valor_alugado_terceiros_formatted: "R$ 4.100,00"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(HabitationAuditLog.where(habitation_id: habitation.id, action: "rental_short_cycle_alert")).to be_empty
  end

  it "preserva contextos legados ambíguos sem ativar o seletor automaticamente" do
    habitation = create(
      :habitation,
      codigo: "REACTIVE-LEGACY-#{SecureRandom.hex(6)}",
      key_location: nil,
      key_location_notes: "Retirar com pessoa indicada pelo proprietário",
      vagas_qtd: 0,
      tipo_vaga: "Privativa",
      numero_box: "B-07",
      publicar_imovelweb_2: false,
      tipo_publicacao_imovelweb_2: "Destaque"
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)

    html = Nokogiri::HTML(response.body)
    key_panel = html.at_css('#habitation_key_location_notes').ancestors.find { |ancestor| ancestor["data-conditional-reveal-target"] == "panel" }
    parking_type = html.at_css('#habitation_tipo_vaga')
    parking_box = html.at_css('#habitation_numero_box')
    portal_group = html.at_css('#habitation_publicar_imovelweb_2').ancestors.find { |ancestor| ancestor["data-controller"].to_s.split.include?("conditional-reveal") }
    portal_panel = portal_group.at_css('[data-conditional-reveal-target="panel"]')

    expect(key_panel["data-conditional-reveal-preserve"]).to eq("true")
    expect(key_panel.key?("hidden")).to be(false)
    expect(parking_type).to be_present
    expect(parking_type.key?("disabled")).to be(false)
    expect(parking_box).to be_present
    expect(parking_box.key?("disabled")).to be(false)
    expect(portal_panel.key?("hidden")).to be(true)
    expect(habitation.reload.publicar_imovelweb_2).to be(false)
  end

  it "renderiza contextos cumulativos para os itens aceitos na permuta" do
    habitation = create(
      :habitation,
      codigo: "PERMUTA-FORM-#{SecureRandom.hex(6)}",
      aceita_permuta_flag: true,
      aceita_permuta_veiculo_flag: true,
      aceita_permuta_imovel_flag: true,
      aceita_permuta_outros_flag: true,
      permuta_veiculo_valor_cents: 80_000_00,
      permuta_valor_cents: 500_000_00,
      permuta_outros_valor_cents: 20_000_00
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)

    html = Nokogiri::HTML(response.body)
    exchange = html.at_css('[data-controller~="habitation-exchange"]')

    expect(exchange).to be_present
    expect(exchange.at_css('[data-habitation-exchange-target="vehiclePanel"]').key?("hidden")).to be(false)
    expect(exchange.at_css('[data-habitation-exchange-target="propertyPanel"]').key?("hidden")).to be(false)
    expect(exchange.at_css('[data-habitation-exchange-target="othersPanel"]').key?("hidden")).to be(false)
    expect(exchange.css('[data-exchange-required="true"][required]').size).to eq(3)
    expect(response.body).to include("Valor do veículo", "Valor do imóvel", "Valor dos outros itens")
  end

  it "persiste os valores e o contexto de cada item da permuta" do
    habitation = create(:habitation, codigo: "PERMUTA-SAVE-#{SecureRandom.hex(6)}")

    patch admin_habitation_path(habitation), params: {
      habitation: {
        aceita_permuta_flag: "1",
        aceita_permuta_veiculo_flag: "1",
        aceita_permuta_imovel_flag: "1",
        aceita_permuta_outros_flag: "1",
        valor_aceito_permuta_formatted: "R$ 715.000,00",
        permuta_veiculo_valor_formatted: "R$ 95.000,00",
        tipo_veiculo_aceito_permuta: "SUV",
        ano_minimo_veiculo_aceito_permuta: "2022",
        permuta_valor_formatted: "R$ 600.000,00",
        permuta_localizacao: "Balneário Camboriú",
        permuta_dormitorios_qtd: "3",
        permuta_suites_qtd: "1",
        permuta_garagens_qtd: "2",
        permuta_outros_valor_formatted: "R$ 20.000,00",
        permuta_outros_descricao: "Embarcação"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload).to have_attributes(
      aceita_permuta_flag: true,
      aceita_permuta_veiculo_flag: true,
      aceita_permuta_imovel_flag: true,
      aceita_permuta_outros_flag: true,
      valor_aceito_permuta_cents: 71_500_000,
      permuta_veiculo_valor_cents: 9_500_000,
      permuta_valor_cents: 60_000_000,
      permuta_outros_valor_cents: 2_000_000,
      permuta_outros_descricao: "Embarcação"
    )
  end

  it "não exibe detalhes de tipos de permuta que não estão selecionados" do
    habitation = create(
      :habitation,
      codigo: "PERMUTA-SHOW-#{SecureRandom.hex(6)}",
      aceita_permuta_flag: true,
      aceita_permuta_veiculo_flag: true,
      aceita_permuta_imovel_flag: false,
      permuta_veiculo_valor_cents: 90_000_00,
      tipo_veiculo_aceito_permuta: "SUV",
      permuta_localizacao: "Dado antigo oculto"
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Valor do veículo", "SUV")
    expect(response.body).not_to include("Dado antigo oculto")
  end

  it "salva as opções públicas de mapa e vista da rua do imóvel" do
    habitation = create(:habitation, codigo: "PUBLIC-MAP-#{SecureRandom.hex(6)}")

    patch admin_habitation_path(habitation), params: {
      habitation: {
        public_map_display_mode: "exact",
        public_street_view_mode: "enabled"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload).to have_attributes(
      public_map_display_mode: "exact",
      public_street_view_mode: "enabled"
    )
  end

  it "posiciona a publicação em portais abaixo dos responsáveis na aba comercial" do
    habitation = create(:habitation, codigo: "PORTAL-FORM-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)

    html = Nokogiri::HTML(response.body)
    side_column = html.at_css("#comercial .ax-commercial-column--side")
    responsible_section = side_column.at_xpath("./section[.//span[normalize-space()='Responsáveis e agenciamento']]")
    portal_section = side_column.at_xpath(
      "./div[contains(concat(' ', normalize-space(@class), ' '), ' portal-publication-section ')]"
    )

    expect(responsible_section).to be_present
    expect(portal_section).to be_present
    expect(portal_section.css("fieldset.ax-radio-group").size).to eq(9)
    expect(side_column.element_children.index(portal_section)).to eq(
      side_column.element_children.index(responsible_section) + 1
    )
  end

  it "mostra a aba Revisão administrativa ao admin e filtra somente captações em revisão da conta" do
    submitted = create(:habitation, :broker_intake, admin_user: admin, intake_status: "submitted_for_admin_review", titulo_anuncio: "Revisão administrativa alvo")
    approved = create(:habitation, :broker_intake, admin_user: admin, intake_status: "admin_approved", titulo_anuncio: "Já liberado para publicação")
    draft = create(:habitation, :broker_intake, admin_user: admin, titulo_anuncio: "Rascunho administrativo")
    other_tenant = Tenant.create!(name: "Outra conta revisão", slug: "other-administrative-review")
    outside = create(:habitation, :broker_intake, tenant: other_tenant, intake_status: "submitted_for_admin_review", titulo_anuncio: "Revisão de outra conta")

    get admin_habitations_path(intake_review: "administrative", ownership: "all")

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    tabs = html.css('.habitations-view-toggle--scope a')
    expect(tabs.map { |tab| tab.text.squish }).to eq(["Meus", "Todos", "Pendente de revisão", "Revisão administrativa"])
    expect(tabs.last["class"]).to include("is-active")
    expect(response.body).to include(submitted.titulo_anuncio)
    [approved, draft, outside].each { |record| expect(response.body).not_to include(record.titulo_anuncio) }

    get admin_habitations_path(intake_review: "administrative", codigo: approved.codigo)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(approved.titulo_anuncio)

    get admin_habitations_path(intake_review: "all", codigo: "")
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css('.habitations-view-toggle--scope .is-active').text.squish).to eq("Todos")
  end

  it "permite a aba Revisão administrativa ao perfil horizontal respeitando o escopo próprio" do
    vertical = default_agent_profile
    horizontal = Profile.create!(tenant: admin.tenant, name: "Operacional revisão", axis: "horizontal", vertical_profile: vertical,
                                 permissions: { "imoveis" => { "view" => true }, "captacoes" => { "view" => true, "scope" => "own" } })
    operator = create(:admin_user, profile: vertical, horizontal_profile: horizontal)
    own = create(:habitation, :broker_intake, admin_user: operator, intake_status: "submitted_for_admin_review", titulo_anuncio: "Revisão própria do operacional")
    outside = create(:habitation, :broker_intake, admin_user: admin, intake_status: "submitted_for_admin_review", titulo_anuncio: "Revisão fora do escopo")
    sign_in operator

    get admin_habitations_path(intake_review: "administrative")

    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).css('.habitations-view-toggle--scope').text).to include("Revisão administrativa")
    expect(response.body).to include(own.titulo_anuncio)
    expect(response.body).not_to include(outside.titulo_anuncio)
  end

  it "oculta e bloqueia a aba Revisão administrativa para perfil vertical comum mesmo com permissão de revisão" do
    profile = default_agent_profile
    profile.update!(permissions: profile.permissions.merge("captacoes" => { "view" => true, "review" => true, "scope" => "all" }))
    broker = create(:admin_user, profile: profile)
    sign_in broker

    get admin_habitations_path
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).css('.habitations-view-toggle--scope').text).not_to include("Revisão administrativa")

    get admin_habitations_path(intake_review: "administrative")
    expect(response).to have_http_status(:forbidden)
    get filter_inspector_admin_habitations_path(intake_review: "administrative"), headers: turbo_frame_headers
    expect(response).to have_http_status(:forbidden)
  end

  it "separa captações restritas da listagem geral de imóveis" do
    draft = create(:habitation, :broker_intake, admin_user: admin, codigo: "DRAFT-#{SecureRandom.hex(6)}", titulo_anuncio: "Captação em rascunho")
    submitted = create(:habitation, :broker_intake, admin_user: admin, codigo: "REV-#{SecureRandom.hex(6)}", intake_status: "submitted_for_admin_review", titulo_anuncio: "Captação finalizada")
    approved = create(:habitation, :broker_intake, admin_user: admin, codigo: "APP-#{SecureRandom.hex(6)}", intake_status: "admin_approved", titulo_anuncio: "Captação aprovada")
    returned = create(:habitation, :broker_intake, admin_user: admin, codigo: "RETURN-#{SecureRandom.hex(6)}", intake_status: "returned_to_broker", titulo_anuncio: "Captação devolvida")
    internal = create(:habitation, :broker_intake, admin_user: admin, codigo: "INT-#{SecureRandom.hex(6)}", intake_status: "internal", titulo_anuncio: "Captação interna")
    published = create(:habitation, :broker_intake, admin_user: admin, codigo: "PUB-#{SecureRandom.hex(6)}", intake_status: "published", titulo_anuncio: "Captação publicada")

    get admin_habitations_path

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Meus imóveis")
    expect(response.body).to include("Todos")
    expect(response.body).to include("Pendente de revisão")
    expect(response.body).to include(internal.titulo_anuncio)
    expect(response.body).to include(published.titulo_anuncio)
    expect(response.body).not_to include(submitted.titulo_anuncio)
    expect(response.body).not_to include(approved.titulo_anuncio)
    expect(response.body).not_to include(draft.titulo_anuncio)
    expect(response.body).not_to include(returned.titulo_anuncio)
    expect(response.body).not_to include("Interno")
    expect(response.body).not_to include("Publicado no site")

    get admin_habitations_path(intake_review: "pending", ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(submitted.titulo_anuncio)
    expect(response.body).to include(approved.titulo_anuncio)
    expect(response.body).not_to include(draft.titulo_anuncio)
    expect(response.body).not_to include(returned.titulo_anuncio)
    expect(response.body).to include("Em revisão administrativa")
    expect(response.body).to include("Publicar no site")
    expect(response.body).not_to include(internal.titulo_anuncio)
    expect(response.body).not_to include(published.titulo_anuncio)

    html = Nokogiri::HTML(response.body)
    expect(response.body).to include("ax-property-chip--intake-review")
    expect(response.body).to include("ax-property-chip--intake-approved")

    get admin_habitations_path(intake_review: "pending", ownership: "all", visualizacao: "tabela")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Em revisão administrativa")
    expect(response.body).to include("Publicar no site")
    expect(response.body).to include("ax-property-chip--intake-review")
    expect(response.body).to include("ax-property-chip--intake-approved")
    expect(response.body).not_to include("Interno")
    expect(response.body).not_to include("Publicado no site")
  end

  it "mostra para o administrativo captações em revisão e aguardando aceite do corretor" do
    manager_profile, administrative_profile = default_administrative_profiles
    administrative = create(:admin_user, profile: manager_profile, horizontal_profile: administrative_profile, name: "Administrativo Revisão")
    submitted = create(:habitation, :broker_intake, admin_user: admin, codigo: "ADM-SUB-#{SecureRandom.hex(6)}", intake_status: "submitted_for_admin_review", titulo_anuncio: "Revisão do administrativo")
    approved = create(:habitation, :broker_intake, admin_user: admin, codigo: "ADM-APP-#{SecureRandom.hex(6)}", intake_status: "admin_approved", titulo_anuncio: "Aguardando corretor aceitar")
    draft = create(:habitation, :broker_intake, admin_user: admin, codigo: "ADM-DRAFT-#{SecureRandom.hex(6)}", intake_status: "draft", titulo_anuncio: "Rascunho do corretor")
    returned = create(:habitation, :broker_intake, admin_user: admin, codigo: "ADM-RETURN-#{SecureRandom.hex(6)}", intake_status: "returned_to_broker", titulo_anuncio: "Devolvido ao corretor")

    sign_in administrative
    get admin_habitations_path(intake_review: "pending", ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(submitted.titulo_anuncio)
    expect(response.body).to include(approved.titulo_anuncio)
    expect(response.body).not_to include(draft.titulo_anuncio)
    expect(response.body).not_to include(returned.titulo_anuncio)
  end

  it "permite sair das pendências para Todos sem restaurar o filtro salvo na sessão" do
    pending = create(:habitation, :broker_intake, admin_user: admin, intake_status: "submitted_for_admin_review", titulo_anuncio: "Pendente da sessão")
    published = create(:habitation, :broker_intake, admin_user: admin, intake_status: "published", titulo_anuncio: "Publicado em Todos")

    get admin_habitations_path(intake_review: "pending", ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(pending.titulo_anuncio)
    expect(response.body).to include("intake_review=all")

    get admin_habitations_path(intake_review: "all", ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(published.titulo_anuncio)
    expect(response.body).not_to include(pending.titulo_anuncio)
    expect(response.body).to include('habitations-view-toggle__item is-active')
  end

  it "respeita a aba pendente ao buscar o código de um imóvel publicado" do
    published = create(:habitation, :broker_intake, admin_user: admin, intake_status: "published", codigo: "PUB-TAB-#{SecureRandom.hex(6)}", titulo_anuncio: "Publicado fora da revisão")
    get admin_habitations_path(intake_review: "pending", ownership: "all", codigo: published.codigo)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(published.titulo_anuncio)

    get admin_habitations_path(intake_review: "all", ownership: "all", codigo: published.codigo)
    expect(response.body).to include(published.titulo_anuncio)
  end

  it "encontra por código captação aguardando publicação no site" do
    approved = create(
      :habitation,
      :broker_intake,
      admin_user: admin,
      codigo: "APP-CODE-#{SecureRandom.hex(6)}",
      intake_status: "admin_approved",
      titulo_anuncio: "Captação aguardando publicação por código"
    )

    get admin_habitations_path(codigo: approved.codigo, ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(approved.codigo)
    expect(response.body).to include(approved.titulo_anuncio)
    expect(response.body).to include("Publicar no site")
  end

  it "mostra para o corretor suas captações em rascunho, revisão e liberar para site" do
    broker_profile = default_agent_profile
    luciana = create(:admin_user, profile: broker_profile, name: "Luciana Indalécio")
    patricia = create(:admin_user, profile: broker_profile, name: "Patrícia Paula")
    own_waiting = create(:habitation, :broker_intake, admin_user: luciana, codigo: "OWN-REV-#{SecureRandom.hex(6)}", intake_status: "admin_approved", titulo_anuncio: "Aguardando aceite Luciana")
    other_waiting = create(:habitation, :broker_intake, admin_user: patricia, codigo: "OTH-REV-#{SecureRandom.hex(6)}", intake_status: "admin_approved", titulo_anuncio: "Aguardando aceite Patrícia")
    submitted = create(:habitation, :broker_intake, admin_user: luciana, codigo: "SUB-REV-#{SecureRandom.hex(6)}", intake_status: "submitted_for_admin_review", titulo_anuncio: "Em revisão administrativa Luciana")
    draft = create(:habitation, :broker_intake, admin_user: luciana, codigo: "DRAFT-REV-#{SecureRandom.hex(6)}", intake_status: "draft", titulo_anuncio: "Rascunho Luciana")

    sign_in luciana
    get admin_habitations_path(intake_review: "pending", ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(own_waiting.titulo_anuncio)
    expect(response.body).not_to include(other_waiting.titulo_anuncio)
    expect(response.body).to include(submitted.titulo_anuncio)
    expect(response.body).to include(draft.titulo_anuncio)
    expect(response.body).to include("Em revisão administrativa")
    expect(response.body).to include("Publicar no site")
  end

  it "abre a etapa inicial antes do cadastro administrativo direto" do
    get new_admin_habitation_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Vamos começar")
    expect(response.body).to include("Tipo de cadastro")
    expect(response.body).to include("Iniciar cadastro")
    expect(response.body).not_to include('novalidate="novalidate"')
  end

  it "exibe apenas status comerciais de abertura na etapa inicial" do
    get new_admin_habitation_path

    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    rendered_statuses = document.css('input[name="habitation[status]"]').map { |input| input["value"] }
    expect(rendered_statuses).to eq(["Venda", "Aluguel", "Venda e Aluguel", "Diária", "Lançamento"])
    expect(response.body).to include("Locação anual", "Locação diária")
    expect(rendered_statuses).not_to include("Pendente", "Suspenso", "Alugado imobiliária", "Alugado terceiros", "Vendido imobiliária", "Vendido terceiros")
  end

  it "abre novo imóvel como cadastro direto fora do fluxo de revisão depois do tipo definido" do
    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "apartamentos",
        categoria: "Apartamento",
        status: "Venda"
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('novalidate="novalidate"')
    expect(response.body).to include("Cadastro direto de imóvel")
    expect(response.body).to include("não passa pelo fluxo de captação/revisão")
    expect(response.body).to include("Criar ficha de captação interna")
    expect(response.body).to include('name="habitation[registration_profile]"')
    expect(response.body).to include('value="imoveis_residenciais"')
    expect(response.body).to include("Imóveis residenciais")
    expect(response.body).not_to include("Enviar para corretor")
    expect(response.body).not_to include("Salvar Interno")
    expect(response.body).to include("Salvar")
    expect(response.body).to include("Salvar e sair")
  end

  it "ajusta os campos exibidos conforme o tipo de cadastro administrativo" do
    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "comerciais_industriais",
        categoria: "Sala Comercial",
        status: "Aluguel"
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Comerciais e industriais")
    expect(response.body).to include("Salas")
    expect(response.body).to include("Banh.")
    expect(response.body).not_to include('name="habitation[dormitorios_qtd]"')
    expect(response.body).not_to include('name="habitation[suites_qtd]"')
  end

  it "renderiza a ficha correta para todos os perfis de cadastro administrativo" do
    checks = {
      "apartamentos" => {
        category: "Apartamento",
        includes: ['name="habitation[dormitorios_qtd]"', 'name="habitation[suites_qtd]"', 'name="habitation[vagas_qtd]"']
      },
      "imoveis_residenciais" => {
        category: "Casa",
        includes: ['name="habitation[dormitorios_qtd]"', 'name="habitation[suites_qtd]"']
      },
      "comerciais_industriais" => {
        category: "Casa Comercial",
        includes: ['name="habitation[salas_qtd]"', 'name="habitation[banheiros_qtd]"'],
        excludes: ['name="habitation[dormitorios_qtd]"', 'name="habitation[suites_qtd]"']
      },
      "empreendimento" => {
        category: "Condomínio",
        includes: ["Empreendimento"],
        excludes: ['name="habitation[vagas_qtd]"']
      },
      "terrenos" => {
        category: "Terreno",
        includes: ['name="habitation[area_terreno_m2]"', 'name="habitation[topografia]"'],
        excludes: ['name="habitation[dormitorios_qtd]"', 'name="habitation[vagas_qtd]"']
      }
    }

    checks.each do |profile, expectation|
      get new_admin_habitation_path, params: {
        habitation: {
          registration_profile: profile,
          categoria: expectation.fetch(:category),
          status: "Venda"
        }
      }

      expect(response).to have_http_status(:ok), "perfil #{profile} deveria renderizar"
      expect(response.body).to include('novalidate="novalidate"')
      expectation.fetch(:includes, []).each { |content| expect(response.body).to include(content), "perfil #{profile} deveria conter #{content}" }
      expectation.fetch(:excludes, []).each { |content| expect(response.body).not_to include(content), "perfil #{profile} não deveria conter #{content}" }
    end
  end

  it "inclui características técnicas padrão para cadastros corporativos e terrenos" do
    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "comerciais_industriais",
        categoria: "Galpão",
        status: "Venda"
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Galpão Cross-Docking")
    expect(response.body).to include("Quantidade de docas")

    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "terrenos",
        categoria: "Terreno",
        status: "Venda"
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Drenagem pluvial")
    expect(response.body).to include("Rede de água")
  end

  it "normaliza categoria incompatível com o tipo de cadastro administrativo" do
    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "apartamentos",
        categoria: "Galpão",
        tipo: "Empreendimento",
        status: "Venda"
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('value="imoveis_residenciais"')
    expect(response.body).to include('value="Unitário"')
    selected_category = Nokogiri::HTML(response.body).at_css("select#habitation_categoria option[selected]")
    expect(selected_category["value"]).to eq("Apartamento")
  end

  it "normaliza categorias legadas para a matriz administrativa atual" do
    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "comerciais_industriais",
        categoria: "Salas/Conjuntos",
        status: "Aluguel"
      }
    }

    expect(response).to have_http_status(:ok)
    selected_category = Nokogiri::HTML(response.body).at_css("select#habitation_categoria option[selected]")
    expect(selected_category["value"]).to eq("Sala Comercial")
    expect(response.body).not_to include(">Salas/Conjuntos<")
  end

  it "renderiza torre para apartamentos e lote/quadra para imóveis em condomínio" do
    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "apartamentos",
        categoria: "Apartamento",
        status: "Venda"
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Torre")
    expect(response.body).not_to include('name="habitation[lote]"')

    get new_admin_habitation_path, params: {
      habitation: {
        registration_profile: "terrenos",
        categoria: "Terreno em Condomínio",
        status: "Venda"
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('name="habitation[lote]"')
    expect(response.body).to include('name="habitation[quadra]"')
    expect(response.body).not_to include(">Torre<")
  end

  it "bloqueia exclusão de imóvel para perfil operacional mesmo com delete e escopo total" do
    tenant = Tenant.create!(name: "Tenant delete #{SecureRandom.hex(3)}", slug: "tenant-delete-#{SecureRandom.hex(3)}")
    profile = Profile.create!(
      tenant: tenant,
      name: "Operations delete #{SecureRandom.hex(3)}",
      axis: "vertical",
      position: 300,
      permissions: {
        "dashboard" => { "view" => true },
        # Excluir virou ação própria: manage já não basta, precisa do switch.
        "imoveis" => { "view" => true, "manage" => true, "delete" => true, "scope" => "all" }
      }
    )
    operator = create(:admin_user, tenant: tenant, profile: profile, role: :editor)
    habitation = create(:habitation, tenant: tenant, admin_user: operator, codigo: "DEL-ALL-#{SecureRandom.hex(6)}")

    sign_in operator

    expect {
      delete admin_habitation_path(habitation)
    }.not_to change(Habitation, :count)

    expect(response).to redirect_to(admin_habitations_path)
    expect(flash[:alert]).to eq("Você não tem permissão para excluir imóveis.")
  end

  it "permite exclusão de imóvel para o dono da conta e exibe o botão no cadastro" do
    habitation = create(:habitation, tenant: admin.tenant, admin_user: admin, codigo: "DEL-OWNER-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(admin_habitation_path(habitation.id))
    expect(response.body).to include("Excluir imóvel")

    expect {
      delete admin_habitation_path(habitation)
    }.to change(Habitation, :count).by(-1)

    expect(response).to redirect_to(admin_habitations_path)
    expect(flash[:notice]).to eq("Imóvel excluído com sucesso.")
  end

  it "permite exclusão de imóvel com interesses históricos de cliente vinculados" do
    habitation = create(:habitation, tenant: admin.tenant, admin_user: admin, codigo: "DEL-CPI-#{SecureRandom.hex(6)}")
    interest = ClientPropertyInterest.create!(
      source_table: "Atendimentos",
      source_key: "DEL-CPI-#{SecureRandom.hex(6)}",
      habitation: habitation,
      admin_user: admin
    )

    expect {
      delete admin_habitation_path(habitation)
    }.to change(Habitation, :count).by(-1)

    expect(response).to redirect_to(admin_habitations_path)
    expect(flash[:notice]).to eq("Imóvel excluído com sucesso.")
    expect(interest.reload.habitation_id).to be_nil
  end

  # A permissão de excluir do perfil não libera o lixeiro: somente o dono da conta.
  it "bloqueia exclusão de imóvel para perfil que gerencia mas não tem permissão de excluir" do
    tenant = Tenant.create!(name: "Tenant team delete #{SecureRandom.hex(3)}", slug: "tenant-team-delete-#{SecureRandom.hex(3)}")
    profile = Profile.create!(
      tenant: tenant,
      name: "Team operations #{SecureRandom.hex(3)}",
      axis: "vertical",
      position: 300,
      permissions: {
        "dashboard" => { "view" => true },
        "imoveis" => { "view" => true, "manage" => true, "delete" => false, "scope" => "team" }
      }
    )
    manager = create(:admin_user, tenant: tenant, profile: profile, role: :editor)
    habitation = create(:habitation, tenant: tenant, admin_user: manager, codigo: "DEL-TEAM-#{SecureRandom.hex(6)}")

    sign_in manager

    expect {
      delete admin_habitation_path(habitation)
    }.not_to change(Habitation, :count)

    expect(response).to redirect_to(admin_habitations_path)
    expect(flash[:alert]).to eq("Você não tem permissão para excluir imóveis.")
  end

  it "permite publicação em massa por permissão operacional com escopo total" do
    tenant = Tenant.create!(name: "Tenant bulk #{SecureRandom.hex(3)}", slug: "tenant-bulk-#{SecureRandom.hex(3)}")
    profile = Profile.create!(
      tenant: tenant,
      name: "Bulk publisher #{SecureRandom.hex(3)}",
      axis: "vertical",
      position: 300,
      permissions: {
        "dashboard" => { "view" => true },
        # Publicar em massa altera imóveis => permissão de editar (antes: manage).
        "imoveis" => { "view" => true, "edit" => true, "scope" => "all" }
      }
    )
    operator = create(:admin_user, tenant: tenant, profile: profile, role: :editor)
    habitation = create(:habitation, tenant: tenant, admin_user: operator, codigo: "BULK-ALL-#{SecureRandom.hex(6)}", exibir_no_site_flag: false)

    sign_in operator

    post bulk_publish_admin_habitations_path, params: {
      selected_ids: [habitation.id],
      action_type: "publicar",
      channels: %w[site]
    }

    expect(response).to have_http_status(:ok)
    expect(habitation.reload.exibir_no_site_flag).to be(true)
  end

  it "impede publicação em massa de imóveis com status comercial inativo" do
    tenant = Tenant.create!(name: "Tenant inactive bulk #{SecureRandom.hex(3)}", slug: "tenant-inactive-bulk-#{SecureRandom.hex(3)}")
    profile = Profile.create!(
      tenant: tenant,
      name: "Inactive bulk publisher #{SecureRandom.hex(3)}",
      axis: "vertical",
      position: 300,
      permissions: {
        "dashboard" => { "view" => true },
        "imoveis" => { "view" => true, "edit" => true, "scope" => "all" }
      }
    )
    operator = create(:admin_user, tenant: tenant, profile: profile, role: :editor)
    suspended = create(:habitation, tenant: tenant, admin_user: operator, codigo: "BULK-SUSP-#{SecureRandom.hex(6)}", status: "Suspenso", motivo_suspensao: "Venda pausada")
    pending = create(:habitation, tenant: tenant, admin_user: operator, codigo: "BULK-PEND-#{SecureRandom.hex(6)}", status: "Pendente")

    sign_in operator

    post bulk_publish_admin_habitations_path, params: {
      selected_ids: [suspended.id, pending.id],
      action_type: "publicar",
      channels: %w[site chaves_na_mao]
    }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error"]).to eq("Nenhum imóvel selecionado pode ser publicado com o status comercial atual.")
    expect(suspended.reload.exibir_no_site_flag).to be(false)
    expect(suspended.publicar_chaves_na_mao).to be(false)
    expect(pending.reload.exibir_no_site_flag).to be(false)
    expect(pending.publicar_chaves_na_mao).to be(false)
  end

  it "despublica somente as diárias ao selecionar todos os imóveis filtrados" do
    daily = create(:habitation, tenant: admin.tenant, status: "Diária", publicar_imovelweb_2: true, tipo_publicacao_imovelweb_2: "destaque")
    monthly = create(:habitation, tenant: admin.tenant, status: "Aluguel", publicar_imovelweb_2: true, tipo_publicacao_imovelweb_2: "super_destaque")
    sale = create(:habitation, tenant: admin.tenant, status: "Venda", publicar_imovelweb_2: true)
    foreign = create(:habitation, tenant: Tenant.create!(name: "Outra conta bulk", slug: "other-bulk-daily"), status: "Diária", publicar_imovelweb_2: true)
    selection = { select_all_filtered: true, filters: { status: ["Diária"] }, action_type: "despublicar" }

    post bulk_publish_eligibility_admin_habitations_path, params: selection.merge(channel: "imovelweb_2")
    expect(response.parsed_body).to include("total" => 1, "eligible" => 1)

    post bulk_publish_admin_habitations_path, params: selection.merge(channels: ["imovelweb_2"])
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["updated"]).to eq(1)
    expect(daily.reload.publicar_imovelweb_2).to be(false)
    expect(daily.tipo_publicacao_imovelweb_2).to eq("destaque")
    expect(monthly.reload.publicar_imovelweb_2).to be(true)
    expect(monthly.tipo_publicacao_imovelweb_2).to eq("super_destaque")
    expect(sale.reload.publicar_imovelweb_2).to be(true)
    expect(foreign.reload.publicar_imovelweb_2).to be(true)
  end

  it "mantém a seleção explícita restrita aos IDs e à conta" do
    selected = create(:habitation, tenant: admin.tenant, status: "Diária", publicar_imovelweb_2: true)
    other = create(:habitation, tenant: admin.tenant, status: "Diária", publicar_imovelweb_2: true)
    foreign = create(:habitation, tenant: Tenant.create!(name: "Outra seleção", slug: "other-selection"), publicar_imovelweb_2: true)

    post bulk_publish_admin_habitations_path, params: {
      selected_ids: [selected.id, foreign.id], channels: ["imovelweb_2"], action_type: "despublicar"
    }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["updated"]).to eq(1)
    expect(selected.reload.publicar_imovelweb_2).to be(false)
    expect(other.reload.publicar_imovelweb_2).to be(true)
    expect(foreign.reload.publicar_imovelweb_2).to be(true)
  end

  it "invalida o cache HTML público ao despublicar imóveis em massa do site" do
    store = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(store)
    habitation = create(:habitation, tenant: admin.tenant, admin_user: admin, codigo: "BULK-VERSION-#{SecureRandom.hex(6)}", exibir_no_site_flag: true)
    # Aquece criações preguiçosas que também sobem a versão (ex.: LayoutSetting no primeiro acesso).
    LayoutSetting.instance(tenant: admin.tenant)
    before = PublicSite::PageVersion.current(admin.tenant_id)

    post bulk_publish_admin_habitations_path, params: {
      selected_ids: [habitation.id],
      action_type: "despublicar",
      channels: %w[site]
    }

    expect(response).to have_http_status(:ok)
    expect(habitation.reload.exibir_no_site_flag).to be(false)
    expect(PublicSite::PageVersion.current(admin.tenant_id)).not_to eq(before)
  end

  it "gera link público de seleção em massa e inclui imóveis comerciais fora do site" do
    first_property = create(:habitation, codigo: "SHARE-#{SecureRandom.hex(4)}", status: "Venda", exibir_no_site_flag: false)
    second_property = create(:habitation, codigo: "SHARE-#{SecureRandom.hex(4)}", status: "Aluguel", exibir_no_site_flag: false)
    daily_property = create(:habitation, codigo: "SHARE-#{SecureRandom.hex(4)}", status: "Diária", exibir_no_site_flag: true)
    other_tenant = Tenant.create!(name: "Outro tenant #{SecureRandom.hex(3)}", slug: "outro-tenant-#{SecureRandom.hex(3)}")
    other_property = create(:habitation, tenant: other_tenant, codigo: "SHARE-#{SecureRandom.hex(4)}", status: "Venda", exibir_no_site_flag: false)

    expect {
      post share_selection_admin_habitations_path, params: {
        selected_ids: [first_property.id, second_property.id, daily_property.id, other_property.id]
      }, headers: { "Accept" => "application/json" }
    }.to change(AiPropertyShareCollection, :count).by(1)

    expect(response).to have_http_status(:ok)
    collection = AiPropertyShareCollection.order(:created_at).last
    expect(collection).to have_attributes(tenant_id: admin.tenant_id, admin_user_id: admin.id)
    expect(collection.habitations).to contain_exactly(first_property, second_property, daily_property)
    expect(response.parsed_body["url"]).to eq(ai_property_share_collection_url(collection.token))
    expect(response.parsed_body["message"]).to eq("Link da seleção copiado. Agora você pode compartilhar.")
  end

  it "não cria seleção em massa quando há menos de dois imóveis compartilháveis" do
    sale_property = create(:habitation, codigo: "SHARE-ONE-#{SecureRandom.hex(4)}", status: "Venda")
    inactive_property = create(:habitation, codigo: "SHARE-ONE-#{SecureRandom.hex(4)}", status: "Suspenso", motivo_suspensao: "Fora de pauta")

    expect {
      post share_selection_admin_habitations_path, params: {
        selected_ids: [sale_property.id, inactive_property.id]
      }, headers: { "Accept" => "application/json" }
    }.not_to change(AiPropertyShareCollection, :count)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error"]).to eq("Selecione ao menos dois imóveis com status Venda, Aluguel ou Diária.")
  end

  it "renderiza o modal de divulgação em lote sem estilos inline" do
    get admin_habitations_path

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    modal = html.at_css("#bulkPublishModal")
    option_blocks = modal.css(".bulk-publish-channel-options[data-channel]")

    expect(modal).to be_present
    expect(modal.css("[style]")).to be_empty
    expect(option_blocks.map { |block| block["data-channel"] }).to eq(
      %w[chaves_na_mao casa_mineira imovelweb imovelweb_2 viva_real_vrsync]
    )
    expect(modal.at_css("[data-bulk-publish-target='eligTotal']")).to be_present
    expect(modal.at_css("[data-bulk-publish-target='eligCount']")).to be_present
  end

  it "bloqueia publicação em massa para perfil operacional limitado à equipe" do
    tenant = Tenant.create!(name: "Tenant bulk team #{SecureRandom.hex(3)}", slug: "tenant-bulk-team-#{SecureRandom.hex(3)}")
    profile = Profile.create!(
      tenant: tenant,
      name: "Bulk team #{SecureRandom.hex(3)}",
      axis: "vertical",
      position: 300,
      permissions: {
        "dashboard" => { "view" => true },
        "imoveis" => { "view" => true, "manage" => true, "scope" => "team" }
      }
    )
    manager = create(:admin_user, tenant: tenant, profile: profile, role: :editor)
    habitation = create(:habitation, tenant: tenant, admin_user: manager, codigo: "BULK-TEAM-#{SecureRandom.hex(6)}", exibir_no_site_flag: false)

    sign_in manager

    post bulk_publish_admin_habitations_path, params: {
      selected_ids: [habitation.id],
      action_type: "publicar",
      channels: %w[site]
    }

    expect(response).to have_http_status(:forbidden)
    expect(habitation.reload.exibir_no_site_flag).to be(false)
  end

  it "exibe ficha interna de captação somente quando o modo é explícito" do
    get new_admin_habitation_path(intake_mode: "paper")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Ficha de captação interna")
    expect(response.body).to include('name="intake_mode"')
    expect(response.body).to include('value="paper"')
    expect(response.body).to include("Enviar para corretor")
    expect(response.body).to include("Salvar Interno")
    expect(response.body).to include("Cadastrar imóvel direto")
    expect(response.body).to include("Salvar")
    expect(response.body).to include("Salvar e sair")
  end

  it "cria imóvel direto sem marcar como captação" do
    expect {
      post admin_habitations_path, params: {
        habitation: {
          categoria: "Apartamento",
          registration_profile: "apartamentos",
          status: "Venda",
          tipo: "Unitário",
          nome_empreendimento: "Edifício Direto #{SecureRandom.hex(4)}",
          bloco: "101",
          address_attributes: {
            logradouro: "Rua Direta #{SecureRandom.hex(4)}",
            numero: "10",
            bairro: "Centro",
            cidade: "Balneário Camboriú",
            uf: "SC"
          }
        }
      }
    }.to change(Habitation, :count).by(1)

    habitation = Habitation.order(:created_at).last
    expect(habitation).not_to be_broker_intake
    expect(habitation.intake_origin).to be_blank
    expect(habitation.registration_profile).to eq("imoveis_residenciais")
  end

  it "cria imóvel direto preservando a consistência do perfil de cadastro" do
    expect {
      post admin_habitations_path, params: {
        habitation: {
          categoria: "Galpão",
          registration_profile: "apartamentos",
          status: "Venda",
          tipo: "Empreendimento",
          nome_empreendimento: "Edifício Normalizado #{SecureRandom.hex(4)}",
          bloco: "301",
          address_attributes: {
            logradouro: "Rua Normalizada #{SecureRandom.hex(4)}",
            numero: "30",
            bairro: "Centro",
            cidade: "Balneário Camboriú",
            uf: "SC"
          }
        }
      }
    }.to change(Habitation, :count).by(1)

    habitation = Habitation.order(:created_at).last
    expect(habitation.registration_profile).to eq("imoveis_residenciais")
    expect(habitation.categoria).to eq("Apartamento")
    expect(habitation.tipo).to eq("Unitário")
  end

  it "cria ficha interna como captação quando o modo paper é enviado" do
    expect {
      post admin_habitations_path, params: {
        intake_mode: "paper",
        habitation: {
          categoria: "Apartamento",
          status: "Venda",
          tipo: "Unitário",
          nome_empreendimento: "Edifício Ficha #{SecureRandom.hex(4)}",
          bloco: "202",
          address_attributes: {
            logradouro: "Rua Ficha #{SecureRandom.hex(4)}",
            numero: "20",
            bairro: "Centro",
            cidade: "Balneário Camboriú",
            uf: "SC"
          }
        }
      }
    }.to change(Habitation.broker_intakes, :count).by(1)

    habitation = Habitation.order(:created_at).last
    expect(habitation).to be_broker_intake
    expect(habitation.intake_status).to eq("draft")
    expect(habitation.exibir_no_site_flag).to eq(false)
  end

  it "mantém ações de revisão administrativa vinculadas ao formulário principal" do
    habitation = create(
      :habitation,
      :broker_intake,
      admin_user: admin,
      intake_status: "submitted_for_admin_review",
      codigo: "REV-ACTION-#{SecureRandom.hex(6)}"
    )

    return_path = admin_habitations_path(ownership: "all", q: habitation.codigo)

    get edit_admin_habitation_path(habitation, return_to: return_path)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="admin_habitation_form"')
    expect(response.body).to include('data-turbo="false"')
    expect(response.body).to include('name="release_to_broker_after_save"')
    expect(response.body).to include('name="save_internal_after_save"')
    expect(response.body.scan('form="admin_habitation_form"').size).to be >= 4
  end

  it "não inclui ações de exclusão de anexos como método do formulário principal" do
    habitation = create(
      :habitation,
      :broker_intake,
      admin_user: admin,
      intake_status: "submitted_for_admin_review",
      codigo: "REV-DOC-#{SecureRandom.hex(6)}"
    )
    habitation.fichas_cadastro.attach(
      io: StringIO.new("ficha"),
      filename: "ficha.txt",
      content_type: "text/plain"
    )
    habitation.autorizacoes_venda.attach(
      io: StringIO.new("autorizacao"),
      filename: "autorizacao.txt",
      content_type: "text/plain"
    )

    return_path = admin_habitations_path(ownership: "all", q: habitation.codigo)

    get edit_admin_habitation_path(habitation, return_to: return_path)

    expect(response).to have_http_status(:ok)
    form_markup = response.body[/<form[^>]*id="admin_habitation_form"[\s\S]*?<\/form>/]
    expect(form_markup).to be_present
    expect(form_markup.scan("<form").size).to eq(1)
    expect(form_markup).not_to include('name="_method" value="delete"')

    ficha_attachment = habitation.fichas_cadastro.attachments.first
    authorization_attachment = habitation.autorizacoes_venda.attachments.first
    expect(response.body).to include(%(form="purge_attachment_#{ficha_attachment.id}"))
    expect(response.body).to include(%(form="purge_attachment_#{authorization_attachment.id}"))
    expect(response.body).to include(%(id="purge_attachment_#{ficha_attachment.id}"))
    expect(response.body).to include(%(id="purge_attachment_#{authorization_attachment.id}"))
    expect(response.body).to include('name="_method" value="delete"')
    [ficha_attachment, authorization_attachment].each do |attachment|
      purge_form_markup = response.body[/<form[^>]*id="purge_attachment_#{attachment.id}"[\s\S]*?<\/form>/]
      expect(purge_form_markup).to be_present
      expect(purge_form_markup).to include('name="return_to"')
      expect(purge_form_markup).to include(%(value="#{CGI.escapeHTML(return_path)}"))
    end
    expect(response.body).to include(purge_attachment_admin_habitation_path(habitation.id, association: "fichas_cadastro", attachment_id: ficha_attachment.id))
    expect(response.body).to include(purge_attachment_admin_habitation_path(habitation.id, association: "autorizacoes_venda", attachment_id: authorization_attachment.id))
  end

  it "exibe no topo o captador vindo dos responsáveis e agenciamento" do
    captador = create(:admin_user, name: "Luciana Indalécio", email: "luciana-captador-card@example.com", phone: nil)
    habitation = create(
      :habitation,
      admin_user: nil,
      codigo: "CAP-TOP-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com captador por vínculo"
    )
    habitation.broker_assignments.create!(admin_user: captador, role: "captador")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Captador")
    expect(response.body).to include("Luciana Indalécio")
    expect(response.body).to include("Captador responsável:")
    expect(response.body).not_to include("Corretor responsável:")
    page = Nokogiri::HTML(response.body)
    captador_card = page.at_css(".ax-captador-card")
    expect(captador_card.text).not_to include("luciana-captador-card@example.com")
  end

  it "exibe nome do empreendimento no cadastro do tipo empreendimento" do
    development = create(
      :habitation,
      tipo: "Empreendimento",
      categoria: "Empreendimento",
      codigo: "54",
      nome_empreendimento: "Empreendimento Centro Cod. 54"
    )

    get edit_admin_habitation_path(development)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Pertence ao empreendimento")
    expect(response.body).to include("Nome do empreendimento")
    expect(response.body).to include("Empreendimento Centro Cod. 54")
  end

  it "abre o cadastro pesquisando pelo código" do
    development = create(
      :habitation,
      tipo: "Empreendimento",
      categoria: "Empreendimento",
      codigo: "54",
      nome_empreendimento: "Empreendimento Centro Cod. 54"
    )

    get search_by_code_admin_habitations_path(codigo: "54")

    expect(response).to have_http_status(:redirect)
    redirect_uri = URI.parse(response.location)
    expect(redirect_uri.path).to eq(edit_admin_habitation_path(development.id))
    redirect_params = Rack::Utils.parse_nested_query(redirect_uri.query)
    expect(redirect_params).to include(
      "return_to" => "/admin/habitations",
      "ownership" => "all",
      "codigo" => "54"
    )
  end

  it "substitui filtro antigo de empreendimento ao pesquisar pelo código" do
    old_development = create(
      :habitation,
      tipo: "Empreendimento",
      categoria: "Empreendimento",
      codigo: "EMP-OLD-#{SecureRandom.hex(4)}",
      nome_empreendimento: "Edifício Capacidade"
    )
    property = create(
      :habitation,
      codigo: "RET-CODE-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel localizado por código",
      nome_empreendimento: "Residencial Correto"
    )

    get admin_habitations_path(ownership: "all", empreendimento_codigo: "name:#{old_development.nome_empreendimento}")
    expect(response).to have_http_status(:ok)

    get search_by_code_admin_habitations_path(codigo: property.codigo)

    expect(response).to have_http_status(:redirect)
    redirect_uri = URI.parse(response.location)
    expect(redirect_uri.path).to eq(edit_admin_habitation_path(property.id))
    redirect_params = Rack::Utils.parse_nested_query(redirect_uri.query)
    expect(redirect_params).to include(
      "return_to" => "/admin/habitations",
      "ownership" => "all",
      "codigo" => property.codigo
    )

    get admin_habitations_path

    expect(response).to redirect_to(admin_habitations_path(ownership: "all", codigo: property.codigo))
  end

  it "filtra código exato no catálogo sem casar códigos parecidos" do
    exact_code = "894#{SecureRandom.random_number(1000..9999)}"
    matching = create(
      :habitation,
      codigo: exact_code,
      titulo_anuncio: "Imóvel com código exato"
    )
    partial_match = create(
      :habitation,
      codigo: "#{exact_code}2",
      titulo_anuncio: "Imóvel com código parecido"
    )

    get admin_habitations_path(ownership: "all", codigo: exact_code)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(matching.titulo_anuncio)
    expect(response.body).not_to include(partial_match.titulo_anuncio)
  end

  it "filtra somente imóveis do DWV na listagem" do
    dwv_property = create(
      :habitation,
      codigo: "DWV-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel vindo do DWV",
      imovel_dwv: "Sim"
    )
    vista_property = create(
      :habitation,
      codigo: "VISTA-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel vindo da Vista",
      imovel_dwv: "Nao"
    )

    get admin_habitations_path(somente_dwv: "1")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Somente imóveis do DWV")
    expect(response.body).to include(dwv_property.titulo_anuncio)
    expect(response.body).not_to include(vista_property.titulo_anuncio)
  end

  it "exibe imóvel DWV no card do catálogo sem atribuir ao usuário fake" do
    create(:admin_user, tenant: admin.tenant, name: "Dwv - Imóveis Pauta", email: "laudicardoso@gmail.com")
    dwv_property = create(
      :habitation,
      tenant: admin.tenant,
      admin_user: nil,
      codigo: "DWV-CARD-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel DWV sem captador direto",
      imovel_dwv: "Sim",
      construtora: " "
    )

    get admin_habitations_path(q: dwv_property.codigo)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(dwv_property.titulo_anuncio)
    expect(response.body).to include("Construtora:")
    expect(response.body).to include("Não informada")
    expect(response.body).not_to include("Dwv - Imóveis Pauta")
  end

  it "exibe o empreendimento abaixo do endereço e acima do captador no card do catálogo" do
    broker = create(:admin_user, tenant: admin.tenant, name: "Adriana Stark")
    habitation = create(
      :habitation,
      tenant: admin.tenant,
      admin_user: broker,
      codigo: "EMP-CARD-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento no edifício",
      nome_empreendimento: "Atlântica Residence",
      address_attributes: {
        logradouro: "Atlântica",
        numero: "1166",
        bairro: "Centro",
        cidade: "Balneário Camboriú",
        uf: "SC"
      }
    )

    get admin_habitations_path(q: habitation.codigo)

    expect(response).to have_http_status(:ok)
    card_text = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(habitation.codigo) }.text
    address_index = card_text.index("Atlântica, 1166")
    development_index = card_text.index("Empreendimento: Atlântica Residence")
    captador_index = card_text.index("Captador: Adriana Stark")

    expect(address_index).to be_present
    expect(development_index).to be > address_index
    expect(captador_index).to be > development_index
  end

  it "exibe proprietário no card do catálogo somente para o primeiro captador vinculado" do
    broker_profile = default_agent_profile
    primary_captador = create(:admin_user, tenant: admin.tenant, profile: broker_profile, name: "Captador Principal")
    secondary_captador = create(:admin_user, tenant: admin.tenant, profile: broker_profile, name: "Captador Secundário")
    owner_name = "Proprietário Catalog #{SecureRandom.hex(4)}"
    habitation = create(
      :habitation,
      tenant: admin.tenant,
      admin_user: secondary_captador,
      codigo: "OWNER-CARD-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com proprietário no card",
      proprietario: owner_name,
      proprietario_email: "catalog-owner@example.com",
      proprietario_celular: "(47) 99999-9999"
    )
    habitation.broker_assignments.create!(admin_user: primary_captador, role: "captador")
    habitation.broker_assignments.create!(admin_user: secondary_captador, role: "captador")

    sign_in primary_captador
    get admin_habitations_path(ownership: "all", q: habitation.codigo)

    expect(response).to have_http_status(:ok)
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(habitation.codigo) }
    expect(card).to be_present
    expect(card.text).to include("Captador: Captador Principal / Captador Secundário")
    expect(card.at_css("[title='Captador Principal | Captador Secundário']")).to be_present
    expect(card.text).to include("Proprietário:")
    expect(card.text).to include(owner_name)
    expect(response.body).to include("https://wa.me/5547999999999")
    expect(response.body).not_to include("catalog-owner@example.com")

    sign_in secondary_captador
    get admin_habitations_path(ownership: "all", q: habitation.codigo)

    expect(response).to have_http_status(:ok)
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(habitation.codigo) }
    expect(card).to be_present
    expect(card.text).to include("Captador: Captador Principal / Captador Secundário")
    expect(card.text).not_to include("Proprietário:")
    expect(response.body).not_to include(owner_name)
    expect(response.body).not_to include("https://wa.me/5547999999999")
    expect(response.body).not_to include("catalog-owner@example.com")
  end

  it "carrega assincronamente todas as fotos do imóvel no fancybox do card e da tabela" do
    pictures = 9.times.map do |index|
      { "url" => "https://dwvimagesv1.b-cdn.net/spec/galeria-#{index + 1}.jpg" }
    end
    habitation = create(
      :habitation,
      tenant: admin.tenant,
      codigo: "GAL-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento com galeria completa",
      pictures:
    )

    get admin_habitations_path(q: habitation.codigo)

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    gallery_links = html.css(%(a[data-fancybox="admin-property-card-#{habitation.id}"]))
    gallery_container = html.at_css(%([data-fancybox-gallery-source-url-value="#{gallery_admin_habitation_path(habitation)}"]))
    visible_gallery_trigger = html.at_css("#habitation_#{habitation.id} .ax-property-card__media-link[data-gallery-open]")
    photo_badge = html.at_css("#habitation_#{habitation.id} .ax-photo-count-badge")
    expect(gallery_links.size).to eq(6)
    expect(gallery_container).to be_present
    expect(visible_gallery_trigger).to be_present
    expect(visible_gallery_trigger.name).to eq("button")
    expect(html.at_css("#habitation_#{habitation.id} .ax-property-card__media-link[href]")).to be_nil
    expect(photo_badge.text.squish).to eq("9 fotos")
    expect(photo_badge.text).not_to include("6 de")

    get admin_habitations_path(q: habitation.codigo, visualizacao: "tabela")

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    gallery_links = html.css(%(a[data-fancybox="admin-property-row-#{habitation.id}"]))
    expect(gallery_links.size).to eq(6)
    table_gallery_trigger = html.at_css(".ax-property-table__thumb-link[data-gallery-open]")
    expect(table_gallery_trigger).to be_present
    expect(table_gallery_trigger.name).to eq("button")
    expect(html.at_css(".ax-property-table__thumb-link[href]")).to be_nil

    get gallery_admin_habitation_path(habitation), as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch("items").pluck("src")).to eq(pictures.pluck("url"))
  end

  it "inclui fotos internas fora do site na galeria admin com sinalização" do
    habitation = create(
      :habitation,
      tenant: admin.tenant,
      codigo: "GAL-HIDDEN-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Casa com foto interna"
    )
    habitation.photos.attach(io: StringIO.new("foto site"), filename: "foto-site.jpg", content_type: "image/jpeg")
    habitation.photos.attach(io: StringIO.new("foto interna"), filename: "foto-interna.jpg", content_type: "image/jpeg")
    attachments = habitation.photos.attachments.order(:id).to_a
    habitation.update!(site_hidden_photo_ids: [attachments.second.id])

    get gallery_admin_habitation_path(habitation), as: :json

    expect(response).to have_http_status(:ok)
    captions = response.parsed_body.fetch("items").pluck("caption")
    expect(captions.size).to eq(2)
    expect(captions.last).to include("Foto interna, fora do site")

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("2 mídias")
    expect(response.body).to include("Foto interna, fora do site")
  end

  it "não exibe badge de canais publicados no card do catálogo" do
    habitation = create(
      :habitation,
      tenant: admin.tenant,
      codigo: "PUB-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel publicado sem badge de canais",
      exibir_no_site_flag: true,
      publicar_imovelweb: true,
      publicar_viva_real_vrsync: true
    )

    get admin_habitations_path(q: habitation.codigo)

    expect(response).to have_http_status(:ok)
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(habitation.codigo) }
    expect(card).to be_present
    expect(card.text).not_to include("Publicado em")
    expect(card.text).not_to include("PUBLICADO EM")
  end

  it "não inclui imóveis apenas vinculados como corretor secundário em Meus imóveis" do
    broker_profile = default_agent_profile
    luciana = create(:admin_user, profile: broker_profile, name: "Luciana Indalécio")
    patricia = create(:admin_user, profile: broker_profile, name: "Patrícia Paula")
    own_property = create(:habitation, admin_user: luciana, codigo: "OWN-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel da Luciana")
    secondary_property = create(:habitation, admin_user: patricia, codigo: "SEC-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel da Patrícia")
    secondary_property.broker_assignments.create!(admin_user: luciana, role: "captador")

    sign_in luciana
    get admin_habitations_path(ownership: "mine")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(own_property.titulo_anuncio)
    expect(response.body).not_to include(secondary_property.titulo_anuncio)
  end

  it "abre imóvel de Todos no detalhe interno para corretor sem permissão de edição" do
    broker_profile = default_agent_profile
    vera = create(:admin_user, profile: broker_profile, name: "Vera Corretora")
    other_broker = create(:admin_user, profile: broker_profile, name: "Outro Corretor")
    other_property = create(
      :habitation,
      admin_user: other_broker,
      codigo: "TODOS-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel de todos para consulta",
      proprietario: "Proprietário Restrito"
    )

    sign_in vera
    get admin_habitations_path(ownership: "all", q: other_property.codigo)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(other_property.titulo_anuncio)
    expect(response.body).to include("Captador:")
    expect(response.body).to include(other_broker.name)
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(other_property.codigo) }
    expect(card).to be_present
    expect(card["style"].to_s).not_to include("height: 240px")
    expect(response.body).to include(CGI.escapeHTML("#{admin_habitation_path(other_property.id)}?return_to=/admin/habitations&ownership=all&q=#{other_property.codigo}&back_anchor=habitation_#{other_property.id}"))
    expect(response.body).not_to include(%(data-clickable-card-url-value="#{CGI.escapeHTML(habitation_path(other_property))}"))

    get gallery_admin_habitation_path(other_property), as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("items")

    get admin_habitation_path(other_property, return_to: admin_habitations_path(ownership: "all", q: other_property.codigo))

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Resumo do imóvel")
    expect(response.body).to include("Dados principais")
    expect(response.body).to include(other_property.titulo_anuncio)
    expect(response.body).to include("Captador")
    expect(response.body).to include(other_broker.name)
    expect(response.body).not_to include("Proprietário</div>")
    expect(response.body).not_to include("Proprietário Restrito")

    get edit_admin_habitation_path(other_property)

    expect(response).to redirect_to(admin_habitations_path)

    patch admin_habitation_path(other_property), params: {
      habitation: {
        status: "Aluguel",
        valor_venda_formatted: "123.000,00",
        titulo_anuncio: "Tentativa de alteração por outro corretor"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(other_property.reload).to have_attributes(
      status: "Venda",
      titulo_anuncio: "Imóvel de todos para consulta"
    )
    expect(other_property.valor_venda_cents).not_to eq(123_000_00)
  end

  it "bloqueia galeria de imóvel fora do catálogo comercial para corretor" do
    broker_profile = default_agent_profile
    vera = create(:admin_user, profile: broker_profile, name: "Vera Corretora")
    other_broker = create(:admin_user, profile: broker_profile, name: "Outro Corretor")
    inactive_property = create(
      :habitation,
      admin_user: other_broker,
      codigo: "INATIVO-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel inativo de outro corretor",
      corretor_nome: other_broker.name
    )
    inactive_property.update_column(:status, "Suspenso")

    sign_out admin
    sign_in vera

    get gallery_admin_habitation_path(inactive_property), as: :json

    expect(response).to redirect_to(admin_habitations_path)
    follow_redirect!
    expect(response.body).to include("Você não tem acesso a este imóvel.")
  end

  it "abre imóvel próprio na aba Todos em visualização interna, não em edição" do
    broker_profile = default_agent_profile
    vera = create(:admin_user, profile: broker_profile, name: "Vera Corretora")
    own_property = create(
      :habitation,
      admin_user: vera,
      codigo: "TODOS-PROP-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel próprio na aba todos"
    )

    sign_in vera
    get admin_habitations_path(ownership: "all", q: own_property.codigo)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(own_property.titulo_anuncio)
    expect(response.body).to include(CGI.escapeHTML("#{admin_habitation_path(own_property.id)}?return_to=/admin/habitations&ownership=all&q=#{own_property.codigo}&back_anchor=habitation_#{own_property.id}"))
    expect(response.body).to include(CGI.escapeHTML("#{edit_admin_habitation_path(own_property.id)}?return_to=/admin/habitations&ownership=all&q=#{own_property.codigo}&back_anchor=habitation_#{own_property.id}"))
  end

  it "permite perfil administrativo com escopo total editar imóvel de outro usuário" do
    administrative_profile = Profile.create!(
      tenant: Tenant.default,
      name: "Administrativo edição #{SecureRandom.hex(6)}",
      axis: Profile::AXES[:vertical],
      position: 180,
      permissions: Profile.default_permissions_for("Administrativo")
    )
    administrative_user = create(:admin_user, profile: administrative_profile, name: "Administrativo catálogo")
    broker = create(:admin_user, profile: default_agent_profile, name: "Corretor responsável")
    habitation = create(
      :habitation,
      admin_user: broker,
      codigo: "ADM-EDIT-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel editável pelo administrativo"
    )
    habitation.address.update!(numero: "101")

    sign_in administrative_user

    get edit_admin_habitation_path(habitation)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Imóvel editável pelo administrativo")

    expect(response.body).not_to include("Você não tem permissão para editar este imóvel.")
  end

  it "permite gerente com escopo de equipe editar imóvel da hierarquia e bloqueia imóvel externo" do
    manager_profile = Profile.create!(
      tenant: Tenant.default,
      name: "Gerente edição #{SecureRandom.hex(6)}",
      axis: Profile::AXES[:vertical],
      position: 700,
      permissions: Profile.default_permissions_for("Gerente")
    )
    manager = create(:admin_user, profile: manager_profile, acting_type: :sales, name: "Gerente catálogo")
    team_broker = create(:admin_user, profile: default_agent_profile, manager: manager, acting_type: :sales, name: "Corretor da equipe")
    outside_broker = create(:admin_user, profile: default_agent_profile, acting_type: :sales, name: "Corretor externo")
    team_property = create(
      :habitation,
      admin_user: team_broker,
      codigo: "TEAM-EDIT-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel da equipe"
    )
    team_property.address.update!(numero: "102")
    outside_property = create(
      :habitation,
      admin_user: outside_broker,
      codigo: "OUT-EDIT-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel externo"
    )

    sign_in manager

    get edit_admin_habitation_path(team_property)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Imóvel da equipe")

    expect(response.body).not_to include("Você não tem permissão para editar este imóvel.")

    get edit_admin_habitation_path(outside_property)
    expect(response).to redirect_to(admin_habitations_path)
  end

  it "bloqueia edição de locação para gerente de venda mesmo dentro da equipe" do
    manager_profile = Profile.create!(
      tenant: Tenant.default,
      name: "Gerente venda #{SecureRandom.hex(6)}",
      axis: Profile::AXES[:vertical],
      position: 702,
      permissions: Profile.default_permissions_for("Gerente")
    )
    manager = create(:admin_user, profile: manager_profile, acting_type: :sales, name: "Gerente venda")
    team_broker = create(:admin_user, profile: default_agent_profile, manager: manager, acting_type: :both, name: "Corretor ambos")
    rental_property = create(
      :habitation,
      admin_user: team_broker,
      codigo: "TEAM-RENT-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel de locação da equipe",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 5_000_00
    )

    sign_in manager

    get admin_habitation_path(rental_property)
    expect(response).to have_http_status(:ok)
    action_links = Nokogiri::HTML(response.body).css(".ax-property-show-actions a").map { |link| link["href"].to_s }
    expect(action_links.grep(%r{/admin/habitations/#{rental_property.id}/edit})).to be_empty

    get edit_admin_habitation_path(rental_property)
    expect(response).to redirect_to(admin_habitations_path)
    follow_redirect!
    expect(response.body).to include("Você não tem permissão para editar este imóvel.")
  end

  it "bloqueia edição de venda para gestora de locação mesmo dentro da equipe" do
    manager_profile = Profile.create!(
      tenant: Tenant.default,
      name: "Gerente locação #{SecureRandom.hex(6)}",
      axis: Profile::AXES[:vertical],
      position: 704,
      permissions: Profile.default_permissions_for("Gerente")
    )
    manager = create(:admin_user, profile: manager_profile, acting_type: :rentals, name: "Gestora locação")
    broker_attrs = { profile: default_agent_profile, acting_type: :rentals, name: "Corretor locação" }
    if AdminUser.column_names.include?("rentals_manager_id")
      broker_attrs[:rentals_manager] = manager
    else
      broker_attrs[:manager] = manager
    end
    team_broker = create(:admin_user, broker_attrs)
    sale_property = create(
      :habitation,
      admin_user: team_broker,
      codigo: "TEAM-SALE-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel de venda da equipe",
      status: "Venda",
      valor_venda_cents: 900_000_00,
      valor_locacao_cents: 0
    )

    sign_in manager

    get admin_habitation_path(sale_property)
    expect(response).to have_http_status(:ok)
    action_links = Nokogiri::HTML(response.body).css(".ax-property-show-actions a").map { |link| link["href"].to_s }
    expect(action_links.grep(%r{/admin/habitations/#{sale_property.id}/edit})).to be_empty

    get edit_admin_habitation_path(sale_property)
    expect(response).to redirect_to(admin_habitations_path)
    follow_redirect!
    expect(response.body).to include("Você não tem permissão para editar este imóvel.")
  end

  it "mostra dados do proprietário para gestor somente quando a área combina com o imóvel" do
    manager_profile = Profile.create!(
      tenant: Tenant.default,
      name: "Gerente proprietário #{SecureRandom.hex(6)}",
      axis: Profile::AXES[:vertical],
      position: 706,
      permissions: Profile.default_permissions_for("Gerente")
    )
    manager = create(:admin_user, profile: manager_profile, acting_type: :sales, name: "Gerente proprietário")
    team_broker = create(:admin_user, profile: default_agent_profile, manager: manager, acting_type: :both, name: "Corretor proprietário")
    sale_property = create(
      :habitation,
      admin_user: team_broker,
      codigo: "OWNER-SALE-#{SecureRandom.hex(6)}",
      status: "Venda",
      valor_venda_cents: 900_000_00,
      valor_locacao_cents: 0,
      proprietario: "Proprietário Venda",
      proprietario_celular: "(47) 98888-0000",
      proprietario_email: "venda@example.com"
    )
    rental_property = create(
      :habitation,
      admin_user: team_broker,
      codigo: "OWNER-RENT-#{SecureRandom.hex(6)}",
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 5_000_00,
      proprietario: "Proprietário Locação",
      proprietario_celular: "(47) 97777-0000",
      proprietario_email: "locacao@example.com"
    )

    sign_in manager

    get admin_habitation_path(sale_property)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Proprietário Venda")
    expect(response.body).to include("55 (47) 98888-0000")
    expect(response.body).to include("https://wa.me/5547988880000")
    expect(response.body).not_to include("venda@example.com")

    get admin_habitation_path(rental_property)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Proprietário Locação")
    expect(response.body).not_to include("55 (47) 97777-0000")
    expect(response.body).not_to include("locacao@example.com")
  end

  it "mostra botão de edição e permite editar imóvel da equipe identificado por nome legado do captador" do
    manager_profile = Profile.create!(
      tenant: Tenant.default,
      name: "Gerente legado #{SecureRandom.hex(6)}",
      axis: Profile::AXES[:vertical],
      position: 705,
      permissions: Profile.default_permissions_for("Gerente")
    )
    manager = create(:admin_user, profile: manager_profile, acting_type: :sales, name: "Emerson Machado")
    team_broker = create(:admin_user, profile: default_agent_profile, manager: manager, acting_type: :sales, name: "Angye Karine")
    outside_broker = create(:admin_user, profile: default_agent_profile, acting_type: :sales, name: "Corretor externo legado")
    team_property = create(
      :habitation,
      admin_user: outside_broker,
      corretor_nome: "Angye Karine",
      codigo: "LEGACY-TEAM-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel legado da equipe"
    )
    outside_property = create(
      :habitation,
      admin_user: outside_broker,
      corretor_nome: "Outro Captador",
      codigo: "LEGACY-OUT-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel legado externo"
    )

    sign_in manager

    get admin_habitations_path(q: team_property.codigo, ownership: "all")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Imóvel legado da equipe")
    expect(response.body).to include(CGI.escapeHTML("#{edit_admin_habitation_path(team_property.id)}?return_to=/admin/habitations&ownership=all&q=#{team_property.codigo}&back_anchor=habitation_#{team_property.id}"))

    get edit_admin_habitation_path(team_property)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Imóvel legado da equipe")

    get edit_admin_habitation_path(outside_property)
    expect(response).to redirect_to(admin_habitations_path)
  end

  it "permite ao corretor alterar somente os campos autorizados do próprio imóvel" do
    broker = create(:admin_user, profile: default_agent_profile, name: "Corretor com edição limitada")
    replacement_owner = create(:admin_user, tenant: broker.tenant)
    property = create(
      :habitation,
      admin_user: broker,
      titulo_anuncio: "Título anterior",
      meta_title: "SEO protegido",
      publicar_imovelweb: false,
      captador_commission_percentage: 3,
      regiao_foco: "Norte"
    )
    property.create_address!(logradouro: "Rua Antiga", bairro: "Centro", cidade: "Itajaí", uf: "SC")

    sign_in broker
    patch admin_habitation_path(property), params: {
      habitation: {
        tipo: "Comercial",
        status: "Aluguel",
        situacao: "Usado",
        titulo_anuncio: "Título permitido",
        proprietario_email: "contato@proprietario.test",
        proprietario_cidade: "Camboriú",
        regiao_foco: "Sul",
        meta_title: "SEO adulterado",
        publicar_imovelweb: true,
        admin_user_id: replacement_owner.id,
        captador_commission_percentage: 9,
        address_attributes: { id: property.address.id, logradouro: "Rua Permitida" }
      }
    }

    expect(response).to have_http_status(:redirect)
    property.reload
    expect(property).to have_attributes(
      tipo: "Unitário",
      status: "Aluguel",
      situacao: "Usado",
      titulo_anuncio: "Título anterior",
      proprietario_email: "contato@proprietario.test",
      admin_user_id: broker.id,
      meta_title: "SEO protegido",
      publicar_imovelweb: false,
      captador_commission_percentage: 3,
      regiao_foco: "Norte"
    )
    expect(property.proprietario_cidade).to eq("Camboriú")
    expect(property.address.reload.logradouro).to eq("Rua Antiga")

    patch admin_habitation_path(property), params: {
      habitation: {
        proprietario_email: "substituido@indevido.test",
        proprietario_cidade: "Cidade substituída"
      }
    }

    expect(property.reload.proprietario_email).to eq("contato@proprietario.test")
    expect(property.proprietario_cidade).to eq("Camboriú")
  end

  it "permite ao administrador configurar avaliação pública na aba SEO e Controle" do
    property = create(:habitation, codigo: "SEO-RATING-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(property)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Avaliação pública")
    expect(response.body).to include("Rich snippet")
    expect(response.body).to include("public_rating_value")
    expect(response.body).to include("public_rating_count")
    expect(response.body).to include("public_rating_source")

    patch admin_habitation_path(property), params: {
      habitation: {
        public_rating_value: "5.0",
        public_rating_count: "4",
        public_rating_source: "Avaliação editorial auditada"
      }
    }

    expect(response).to have_http_status(:redirect)
    expect(property.reload).to have_attributes(
      public_rating_value: BigDecimal("5.0"),
      public_rating_count: 4,
      public_rating_source: "Avaliação editorial auditada"
    )
  end

  it "preserva e migra o endereço legado quando o corretor altera somente o aluguel" do
    broker = create(:admin_user, profile: default_agent_profile, name: "Corretor com imóvel legado")
    property = create(
      :habitation,
      admin_user: broker,
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 6_000_00,
      valor_condominio_cents: 100,
      valor_iptu_cents: 100,
      valor_total_aluguel_cents: 5_500_00
    )
    property.address.destroy!
    property.update_columns(
      tipo_endereco: "Rua",
      endereco: "1101",
      numero: "8466",
      complemento: "Apartamento 1201",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC",
      cep: "88330-774",
      pais: "Brasil"
    )

    sign_in broker
    patch admin_habitation_path(property), params: {
      habitation: { valor_locacao_formatted: "6.500,00" }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(property.reload.valor_locacao_cents).to eq(6_500_00)
    expect(property.valor_total_aluguel_cents).to be_nil
    expect(property.address).to have_attributes(
      tipo_endereco: "Rua",
      logradouro: "1101",
      numero: "8466",
      complemento: "Apartamento 1201",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC",
      cep: "88330-774",
      pais: "Brasil"
    )
  end

  it "não substitui o endereço existente quando o formulário omite seu id e a atualização falha" do
    property = create(:habitation, captador_commission_percentage: 3)
    property.address.update!(imediacoes: ["Centro"])
    original_address_id = property.address.id

    patch admin_habitation_path(property), params: {
      habitation: {
        captador_commission_percentage: "101",
        address_attributes: { imediacoes: ["Praia Brava"] }
      }
    }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(Address.exists?(original_address_id)).to be(true)
    expect(property.reload.address).to have_attributes(
      id: original_address_id,
      imediacoes: ["Centro"]
    )
  end

  it "altera somente o aluguel quando o imóvel ainda não possui endereço recuperável" do
    broker = create(:admin_user, profile: default_agent_profile, name: "Corretor sem endereço")
    property = create(
      :habitation,
      admin_user: broker,
      status: "Aluguel",
      valor_venda_cents: 0,
      valor_locacao_cents: 4_000_00
    )
    property.address.destroy!
    property.update_columns(endereco: nil, bairro: nil, cidade: nil, uf: nil, pais: "Brasil")

    sign_in broker
    patch admin_habitation_path(property), params: {
      habitation: {
        valor_locacao_formatted: "4.500,00",
        address_attributes: {
          logradouro: "",
          bairro: "",
          cidade: "",
          uf: "",
          imediacoes: [""]
        }
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(property.reload).to have_attributes(
      valor_locacao_cents: 4_500_00,
      endereco: nil,
      bairro: nil,
      cidade: nil,
      uf: nil
    )
    expect(property.address).to be_nil
  end

  it "permite ao admin consultar imóveis de inativos sem oferecê-los para atribuição" do
    broker = create(:admin_user, tenant: admin.tenant, active: false, name: "Corretora Inativa Catálogo")
    property = create(:habitation, tenant: admin.tenant, admin_user: broker, titulo_anuncio: "Carteira histórica de imóveis")

    get filter_inspector_admin_habitations_path(ownership: "all"), headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(broker.name)
    expect(controller.send(:habitation_visible_admin_users)).not_to include(broker)

    get admin_habitations_path(ownership: "all", corretor_id: broker.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(property.titulo_anuncio)

    manager_profile = admin.tenant.profiles.find_by!(key: "gerente")
    manager_profile.update!(permissions: Profile.default_permissions_for("Gerente"))
    sign_in create(:admin_user, tenant: admin.tenant, profile: manager_profile)
    get filter_inspector_admin_habitations_path(ownership: "all"), headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(broker.name)

    get admin_habitations_path(ownership: "all", corretor_id: broker.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(property.titulo_anuncio)

    sign_in create(:admin_user, tenant: admin.tenant, profile: default_agent_profile)
    get filter_inspector_admin_habitations_path(ownership: "all"), headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(broker.name)
  end

  it "permite que corretor filtre imóveis por colegas da mesma conta no catálogo" do
    broker_profile = default_agent_profile
    luciana = create(:admin_user, profile: broker_profile, name: "Luciana Filtro")
    patricia = create(:admin_user, profile: broker_profile, name: "Patrícia Filtro")
    other_tenant = Tenant.create!(name: "Outra conta filtros #{SecureRandom.hex(4)}", slug: "outra-conta-filtros-#{SecureRandom.hex(4)}")
    outside_broker = create(:admin_user, tenant: other_tenant, name: "Corretor Outra Conta")
    own_property = create(
      :habitation,
      admin_user: luciana,
      codigo: "FILTRO-OWN-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel da Luciana no filtro"
    )
    other_property = create(
      :habitation,
      admin_user: patricia,
      codigo: "FILTRO-OTHER-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel da Patrícia no filtro"
    )
    outside_property = create(
      :habitation,
      tenant: other_tenant,
      admin_user: outside_broker,
      codigo: "FILTRO-OUTSIDE-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel de outra conta no filtro"
    )

    sign_in luciana
    get filter_inspector_admin_habitations_path(ownership: "all"), headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('name="corretor_id[]"')
    expect(response.body).to include("Luciana Filtro")
    expect(response.body).to include("Patrícia Filtro")
    expect(response.body).not_to include("Corretor Outra Conta")
    expect(response.body).not_to include('name="proprietor_id"')

    get admin_habitations_path(ownership: "mine", corretor_id: patricia.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(own_property.titulo_anuncio)
    expect(response.body).to include(other_property.titulo_anuncio)
    expect(response.body).not_to include(outside_property.titulo_anuncio)

    get admin_habitations_path(ownership: "mine", corretor_id: outside_broker.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(own_property.titulo_anuncio)
    expect(response.body).not_to include(other_property.titulo_anuncio)
    expect(response.body).not_to include(outside_property.titulo_anuncio)
  end

  it "permite filtro de corretor de imóveis por colegas fora da subárvore no catálogo" do
    tenant = admin.tenant
    manager_profile = Profile.create!(
      tenant: tenant,
      name: "Gestor Imóveis #{SecureRandom.hex(4)}",
      axis: "vertical",
      position: 700,
      permissions: {
        "dashboard" => { "view" => true },
        "imoveis" => { "view" => true, "manage" => true, "scope" => "team" }
      }
    )
    agent_profile = tenant.profiles.find_by!(key: "agent")
    manager = create(:admin_user, tenant: tenant, profile: manager_profile, manager: admin, name: "Gestor Imóveis")
    subordinate = create(:admin_user, tenant: tenant, profile: agent_profile, manager: manager, name: "Subordinado Imóveis")
    peer = create(:admin_user, tenant: tenant, profile: agent_profile, manager: admin, name: "Par Imóveis")
    manager_property = create(:habitation, tenant: tenant, admin_user: manager, codigo: "GESTOR-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel do gestor")
    subordinate_property = create(:habitation, tenant: tenant, admin_user: subordinate, codigo: "SUB-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel do subordinado")
    peer_property = create(:habitation, tenant: tenant, admin_user: peer, codigo: "PEER-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel do par")

    sign_in manager

    get filter_inspector_admin_habitations_path(ownership: "all"), headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Gestor Imóveis")
    expect(response.body).to include("Subordinado Imóveis")
    expect(response.body).to include("Par Imóveis")

    get admin_habitations_path(ownership: "mine", corretor_id: peer.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(manager_property.titulo_anuncio)
    expect(response.body).not_to include(subordinate_property.titulo_anuncio)
    expect(response.body).to include(peer_property.titulo_anuncio)
  end

  it "combina status, categoria e Frente Mar sem trazer imóveis incompatíveis" do
    matching = create(
      :habitation,
      codigo: "FILTRO-OK-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento venda frente mar correto",
      status: "Venda",
      categoria: "Apartamento",
      frente_mar_avenida_atlantica_flag: true
    )
    wrong_category = create(
      :habitation,
      codigo: "FILTRO-CASA-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Casa frente mar fora do filtro",
      status: "Venda",
      categoria: "Casa",
      frente_mar_avenida_atlantica_flag: true
    )
    wrong_status = create(
      :habitation,
      codigo: "FILTRO-ALUGUEL-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento aluguel frente mar fora do filtro",
      status: "Aluguel",
      categoria: "Apartamento",
      frente_mar_avenida_atlantica_flag: true
    )
    vista_only = create(
      :habitation,
      codigo: "FILTRO-VISTA-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento vista mar não é frente mar",
      status: "Venda",
      categoria: "Apartamento",
      vista_frente_mar_flag: true,
      caracteristicas: ["Vista Mar"]
    )

    get admin_habitations_path(
      ownership: "all",
      status: "Venda",
      categoria: "Apartamento",
      amenities: ["Frente Mar"]
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(matching.titulo_anuncio)
    expect(response.body).not_to include(wrong_category.titulo_anuncio)
    expect(response.body).not_to include(wrong_status.titulo_anuncio)
    expect(response.body).not_to include(vista_only.titulo_anuncio)
  end

  it "aplica o pill Frente Mar com a mesma regra estrita do checkbox" do
    matching = create(
      :habitation,
      codigo: "PILL-FRENTE-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento pill frente mar correto",
      status: "Venda",
      categoria: "Apartamento Garden",
      caracteristicas: ["Frente Mar"]
    )
    vista_only = create(
      :habitation,
      codigo: "PILL-VISTA-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento pill vista mar fora",
      status: "Venda",
      categoria: "Apartamento",
      vista_frente_mar_flag: true,
      caracteristicas: ["Vista Mar"]
    )

    get admin_habitations_path(
      ownership: "all",
      status: "Venda",
      categoria: "Apartamento",
      scope: "frente_mar"
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(matching.titulo_anuncio)
    expect(response.body).not_to include(vista_only.titulo_anuncio)
  end

  it "filtra corretor também pelo responsável principal do imóvel" do
    admin = create(:admin_user, :admin)
    broker = create(:admin_user, name: "Corretor Principal #{SecureRandom.hex(4)}")
    other_broker = create(:admin_user, name: "Outro Corretor #{SecureRandom.hex(4)}")
    owned_by_broker = create(
      :habitation,
      admin_user: broker,
      codigo: "CORRETOR-OK-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel do corretor principal"
    )
    owned_by_other = create(
      :habitation,
      admin_user: other_broker,
      codigo: "CORRETOR-OUTRO-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel de outro corretor"
    )

    sign_in admin
    get admin_habitations_path(ownership: "all", corretor_id: broker.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(owned_by_broker.titulo_anuncio)
    expect(response.body).not_to include(owned_by_other.titulo_anuncio)
  end

  it "combina múltiplas categorias, corretores, bairros comerciais, situações e empreendimentos" do
    first_broker = create(:admin_user, name: "Corretor Multi A")
    second_broker = create(:admin_user, name: "Corretor Multi B")
    outside_broker = create(:admin_user, name: "Corretor Multi C")
    first_development = create(:habitation, codigo: "DEV-MULTI-A", tipo: "Empreendimento", categoria: "Empreendimento", nome_empreendimento: "Multi A")
    second_development = create(:habitation, codigo: "DEV-MULTI-B", tipo: "Empreendimento", categoria: "Empreendimento", nome_empreendimento: "Multi B")
    other_development = create(:habitation, codigo: "DEV-MULTI-C", tipo: "Empreendimento", categoria: "Empreendimento", nome_empreendimento: "Multi C")
    first_match = create(
      :habitation,
      admin_user: first_broker,
      codigo: "MULTI-OK-A",
      titulo_anuncio: "Filtro multi apartamento",
      categoria: "Apartamento",
      situacao: "Novo",
      bairro_comercial: "Centro",
      codigo_empreendimento: first_development.codigo
    )
    second_match = create(
      :habitation,
      admin_user: second_broker,
      codigo: "MULTI-OK-B",
      titulo_anuncio: "Filtro multi casa",
      categoria: "Casa",
      situacao: "Usado",
      bairro_comercial: "Barra Sul",
      codigo_empreendimento: second_development.codigo
    )
    outside = create(
      :habitation,
      admin_user: outside_broker,
      codigo: "MULTI-OUT",
      titulo_anuncio: "Filtro multi fora",
      categoria: "Terreno",
      situacao: "Construção",
      bairro_comercial: "Praia Brava",
      codigo_empreendimento: other_development.codigo
    )

    get admin_habitations_path(
      ownership: "all",
      categoria: %w[Apartamento Casa],
      corretor_id: [first_broker.id, second_broker.id],
      bairro_comercial: ["Centro", "Barra Sul"],
      situacao: %w[Novo Usado],
      empreendimento_codigo: [
        Admin::HabitationDevelopmentFilterOptions.development_value(first_development.codigo),
        Admin::HabitationDevelopmentFilterOptions.development_value(second_development.codigo)
      ]
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(first_match.titulo_anuncio)
    expect(response.body).to include(second_match.titulo_anuncio)
    expect(response.body).not_to include(outside.titulo_anuncio)
  end

  it "ordena 'Mais recentes' pela última atividade humana e ignora sincronizações técnicas" do
    human_edited = create(
      :habitation,
      codigo: "8826",
      titulo_anuncio: "Imóvel alterado por humano",
      data_cadastro_crm: 10.days.ago,
      updated_at: 2.days.ago
    )
    synced_by_dwv = create(
      :habitation,
      codigo: "9999",
      titulo_anuncio: "Imóvel sincronizado pelo DWV",
      data_cadastro_crm: 1.hour.from_now,
      data_atualizacao_crm: 3.hours.from_now,
      last_sync_at: 3.hours.from_now,
      updated_at: 3.hours.from_now
    )
    create(:habitation_audit_log, habitation: human_edited, admin_user: admin, source: "admin", created_at: 2.hours.from_now)
    create(:habitation_audit_log, habitation: synced_by_dwv, admin_user: admin, source: "integracao", created_at: 3.hours.from_now)

    get admin_habitations_path(sort: "data_cadastro_crm", direction: "desc")

    expect(response).to have_http_status(:ok)
    expect(response.body.index(human_edited.titulo_anuncio)).to be < response.body.index(synced_by_dwv.titulo_anuncio)
  end

  it "ordena o catálogo por valor de venda crescente e decrescente" do
    low = create(:habitation, titulo_anuncio: "Preço baixo ordenação", cidade: "Cidade Ordenação Valor", valor_venda_cents: 800_000_00)
    middle = create(:habitation, titulo_anuncio: "Preço médio ordenação", cidade: "Cidade Ordenação Valor", valor_venda_cents: 1_600_000_00)
    high = create(:habitation, titulo_anuncio: "Preço alto ordenação", cidade: "Cidade Ordenação Valor", valor_venda_cents: 2_500_000_00)
    [low, middle, high].each { |habitation| habitation.address.update!(cidade: "Cidade Ordenação Valor") }

    get admin_habitations_path(
      ownership: "all",
      cidade: ["Cidade Ordenação Valor"],
      min_price: "800000",
      max_price: "2500000",
      sort: "valor_venda_cents",
      direction: "asc"
    )

    expect(response).to have_http_status(:ok)
    expect(response.body.index(low.titulo_anuncio)).to be < response.body.index(middle.titulo_anuncio)
    expect(response.body.index(middle.titulo_anuncio)).to be < response.body.index(high.titulo_anuncio)

    get admin_habitations_path(
      ownership: "all",
      cidade: ["Cidade Ordenação Valor"],
      min_price: "800000",
      max_price: "2500000",
      sort: "valor_venda_cents",
      direction: "desc"
    )

    expect(response).to have_http_status(:ok)
    expect(response.body.index(high.titulo_anuncio)).to be < response.body.index(middle.titulo_anuncio)
    expect(response.body.index(middle.titulo_anuncio)).to be < response.body.index(low.titulo_anuncio)
  end

  it "filtra cidade do proprietário atual e legado sem confundir com a cidade do imóvel" do
    owner = create(:proprietor, city: "São José")
    current = create(:habitation, proprietor: owner, titulo_anuncio: "Cidade proprietario atual")
    legacy = create(:habitation, proprietario_cidade: "São José", titulo_anuncio: "Cidade proprietario legado")
    other = create(:habitation, proprietor: create(:proprietor, city: "Itajaí"), proprietario_cidade: "São José", titulo_anuncio: "Cidade antiga substituida")
    unrelated = create(:habitation, observacoes_visitas: "Observação: São José", titulo_anuncio: "Cidade somente no endereco")
    unrelated.address.update!(cidade: "São José")
    other_tenant = Tenant.create!(name: "Outra conta", slug: "owner-city-other")
    outside = create(:habitation, tenant: other_tenant, proprietario_cidade: "São José", titulo_anuncio: "Cidade de outra conta")

    get admin_habitations_path(proprietario_cidade: "sao jo")

    expect(response).to have_http_status(:ok)
    [current, legacy].each { |record| expect(response.body).to include(record.titulo_anuncio) }
    [other, unrelated, outside].each { |record| expect(response.body).not_to include(record.titulo_anuncio) }
    html = Nokogiri::HTML(response.body)
    expect(html.css(".habitations-active-filter-chips").text).to include("Cidade do proprietário: sao jo")

    get filter_inspector_admin_habitations_path(proprietario_cidade: "sao jo"), headers: turbo_frame_headers
    input = Nokogiri::HTML(response.body).at_css('input[type="text"][name="proprietario_cidade"]')
    expect(input["value"]).to eq("sao jo")
    section = input.ancestors.find { |node| node["class"].to_s.split.include?("ax-filter-section") }
    expect(section.text).to include("Negociação")

    get admin_habitations_path
    follow_redirect! if response.redirect?
    expect(response.body).to include(current.titulo_anuncio)
    expect(response.body).not_to include(other.titulo_anuncio)

    get admin_habitations_path(clear_filters: "1")
    follow_redirect! if response.redirect?
    expect(response.body).to include(other.titulo_anuncio)
  end

  it "trata curingas da cidade do proprietário como texto e não busca nas outras notas" do
    create(:habitation, proprietario_cidade: "São José", observacoes_visitas: "Cidade do proprietário: São José\nObservação: Itajaí")

    get admin_habitations_path(proprietario_cidade: "%")
    expect(response).to have_http_status(:ok)
    expect(controller.view_assigns["habitations"]).to be_empty

    get admin_habitations_path(proprietario_cidade: "Itajaí")
    expect(response).to have_http_status(:ok)
    expect(controller.view_assigns["habitations"]).to be_empty
  end

  it "filtra por rua e número na localização do catálogo" do
    structured = create(:habitation, codigo: "RUA-EST-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel Rua Estruturada")
    structured.create_address!(
      tipo_endereco: "Rua",
      logradouro: "Central Norte",
      numero: "10",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    other = create(:habitation, codigo: "RUA-OUT-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel Rua Diferente")
    other.address.update!(
      tipo_endereco: "Avenida",
      logradouro: "Atlântica",
      numero: "500",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    get admin_habitations_path(logradouro: "Central Norte")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(structured.titulo_anuncio)
    expect(response.body).not_to include(other.titulo_anuncio)

    get admin_habitations_path(numero: "500")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(other.titulo_anuncio)
    expect(response.body).not_to include(structured.titulo_anuncio)
  end

  it "ignora filtro legado de bairro removido da localização" do
    centro = create(:habitation, codigo: "BAIRRO-CENTRO-#{SecureRandom.hex(4)}", titulo_anuncio: "Imóvel bairro Centro").tap { |habitation| habitation.address.update!(bairro: "Centro") }
    barra = create(:habitation, codigo: "BAIRRO-BARRA-#{SecureRandom.hex(4)}", titulo_anuncio: "Imóvel bairro Barra Sul").tap { |habitation| habitation.address.update!(bairro: "Barra Sul") }
    outro = create(:habitation, codigo: "BAIRRO-OUTRO-#{SecureRandom.hex(4)}", titulo_anuncio: "Imóvel bairro Outro").tap { |habitation| habitation.address.update!(bairro: "Nações") }

    get admin_habitations_path(bairro: ["Centro", "Barra Sul"])

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(centro.titulo_anuncio)
    expect(response.body).to include(barra.titulo_anuncio)
    expect(response.body).to include(outro.titulo_anuncio)
    expect(response.body).not_to include("Bairro: Centro, Barra Sul")
  end

  it "inclui nome de prédio sem cadastro de empreendimento no filtro de imóveis" do
    standalone_unit = create(
      :habitation,
      codigo: "PREDIO-UNIT-#{SecureRandom.hex(6)}",
      tipo: "Unitário",
      codigo_empreendimento: nil,
      nome_empreendimento: "Residencial Sem Cadastro",
      titulo_anuncio: "Unidade com prédio direto"
    )
    standalone_unit_same_name = create(
      :habitation,
      codigo: "PREDIO-UNIT-#{SecureRandom.hex(6)}",
      tipo: "Unitário",
      codigo_empreendimento: nil,
      nome_empreendimento: "residencial sem cadastro",
      titulo_anuncio: "Unidade com prédio direto em caixa baixa"
    )
    other_property = create(
      :habitation,
      codigo: "PREDIO-OTHER-#{SecureRandom.hex(6)}",
      tipo: "Unitário",
      codigo_empreendimento: nil,
      nome_empreendimento: "Outro Prédio",
      titulo_anuncio: "Outro imóvel"
    )
    linked_development = create(
      :habitation,
      codigo: "DEV-LINKED-#{SecureRandom.hex(6)}",
      tipo: "Empreendimento",
      categoria: "Empreendimento",
      nome_empreendimento: "Empreendimento Vinculado",
      titulo_anuncio: "Empreendimento vinculado"
    )
    linked_property = create(
      :habitation,
      codigo: "PREDIO-LINKED-#{SecureRandom.hex(6)}",
      tipo: "Unitário",
      codigo_empreendimento: linked_development.codigo,
      nome_empreendimento: "Prédio Vinculado Manual",
      titulo_anuncio: "Unidade vinculada com nome manual"
    )

    get filter_inspector_admin_habitations_path, headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Residencial Sem Cadastro")
    expect(response.body).not_to include("Prédio Vinculado Manual")

    get admin_habitations_path(empreendimento_codigo: "name:Residencial Sem Cadastro")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(standalone_unit.titulo_anuncio)
    expect(response.body).to include(standalone_unit_same_name.titulo_anuncio)
    expect(response.body).not_to include(other_property.titulo_anuncio)
    expect(response.body).not_to include(linked_property.titulo_anuncio)

    get admin_habitations_path(empreendimento_codigo: "Residencial Sem Cadastro")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(standalone_unit.titulo_anuncio)
    expect(response.body).to include(standalone_unit_same_name.titulo_anuncio)
    expect(response.body).not_to include(other_property.titulo_anuncio)
  end

  it "cruza código e nome do empreendimento no filtro para incluir unidades vinculadas por qualquer das chaves" do
    development_code = "DEV-LUZ-#{SecureRandom.hex(6)}"
    development_name = "Luz do Mar Residencial"
    create(
      :habitation,
      codigo: development_code,
      tipo: "Empreendimento",
      categoria: "Empreendimento",
      nome_empreendimento: development_name,
      titulo_anuncio: development_name
    )
    linked_by_code = create(
      :habitation,
      codigo: "UNIT-LUZ-CODE-#{SecureRandom.hex(6)}",
      codigo_empreendimento: development_code,
      nome_empreendimento: nil,
      titulo_anuncio: "Apto 1101"
    )
    linked_by_name = create(
      :habitation,
      codigo: "UNIT-LUZ-NAME-#{SecureRandom.hex(6)}",
      codigo_empreendimento: nil,
      nome_empreendimento: development_name,
      titulo_anuncio: "Apto 2202"
    )
    other_property = create(
      :habitation,
      codigo: "UNIT-LUZ-OTHER-#{SecureRandom.hex(6)}",
      codigo_empreendimento: nil,
      nome_empreendimento: "Outro Residencial",
      titulo_anuncio: "Outro Apto"
    )

    get admin_habitations_path(empreendimento_codigo: "dev:#{development_code}")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(linked_by_code.titulo_anuncio)
    expect(response.body).to include(linked_by_name.titulo_anuncio)
    expect(response.body).not_to include(other_property.titulo_anuncio)

    get admin_habitations_path(empreendimento_codigo: "name:#{development_name}")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(linked_by_code.titulo_anuncio)
    expect(response.body).to include(linked_by_name.titulo_anuncio)
    expect(response.body).not_to include(other_property.titulo_anuncio)
  end

  it "filtra empreendimento por corretor sem erro de distinct com ordenação" do
    broker = create(:admin_user, name: "Laudi Cardoso")
    development_code = "DEV-BROKER-#{SecureRandom.hex(6)}"
    create(:habitation, codigo: development_code, tipo: "Empreendimento", nome_empreendimento: "Residencial Broker")
    matching = create(
      :habitation,
      codigo: "EMP-BROKER-#{SecureRandom.hex(6)}",
      codigo_empreendimento: development_code,
      titulo_anuncio: "Imóvel do corretor filtrado",
      address_attributes: {
        logradouro: "Rua Empreendimento",
        numero: "183",
        bairro: "Centro",
        cidade: "Balneário Camboriú",
        uf: "SC"
      }
    )
    other_property = create(
      :habitation,
      codigo: "EMP-OTHER-#{SecureRandom.hex(6)}",
      codigo_empreendimento: development_code,
      titulo_anuncio: "Imóvel de outro corretor",
      address_attributes: {
        logradouro: "Rua Empreendimento",
        numero: "184",
        bairro: "Centro",
        cidade: "Balneário Camboriú",
        uf: "SC"
      }
    )
    matching.broker_assignments.create!(admin_user: broker, role: "captador")

    get admin_habitations_path(empreendimento_codigo: "dev:#{development_code}", corretor_id: broker.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(matching.titulo_anuncio)
    expect(response.body).to include("Empreendimento: Residencial Broker")
    expect(response.body).not_to include(other_property.titulo_anuncio)

    get admin_habitations_path(empreendimento_codigo: development_code, corretor_id: broker.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(matching.titulo_anuncio)
    expect(response.body).not_to include(other_property.titulo_anuncio)
  end

  it "preserva filtros da listagem ao editar e salvar saindo" do
    habitation = create(:habitation, codigo: "RET-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel com retorno")
    habitation.address.update!(
      logradouro: "Rua Retorno",
      numero: "123",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    return_path = admin_habitations_path(q: habitation.codigo, status: habitation.status)

    get return_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(CGI.escapeHTML("#{edit_admin_habitation_path(habitation.id)}?return_to=/admin/habitations&q=#{habitation.codigo}&status=#{habitation.status}&back_anchor=habitation_#{habitation.id}"))

    get edit_admin_habitation_path(habitation.id, return_to: return_path)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(ERB::Util.html_escape(return_path))
    edit_html = Nokogiri::HTML(response.body)
    authenticity_token =
      edit_html.at_css(%(input[name="authenticity_token"]))&.[]("value") ||
      edit_html.at_css(%(meta[name="csrf-token"]))&.[]("content")
    expect(authenticity_token).to be_present

    patch admin_habitation_path(habitation.id), params: {
      authenticity_token: authenticity_token,
      return_to: return_path,
      save_navigation: "exit",
      habitation: {
        titulo_anuncio: "Imóvel com retorno atualizado",
        address_attributes: {
          id: habitation.address.id,
          logradouro: "Rua Retorno",
          numero: "123",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC"
        }
      }
    }, headers: { "X-CSRF-Token" => authenticity_token }

    expect(response).to redirect_to(return_path)
  end

  it "preserva filtros avançados ao abrir o imóvel pelo catálogo e voltar" do
    habitation = create(
      :habitation,
      codigo: "RET-ADV-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com retorno avançado",
      nome_empreendimento: "Vermont",
      categoria: "Apartamento",
      status: "Venda"
    )
    return_path = admin_habitations_path(
      ownership: "all",
      empreendimento_codigo: "name:Vermont",
      corretor_id: "",
      status: "",
      categoria: "",
      visualizacao: "tabela"
    )

    get return_path

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    card_link = html.at_css(%([data-clickable-card-url-value*="/admin/habitations/#{habitation.id}"]))
    expect(card_link).to be_present
    card_url = CGI.unescapeHTML(card_link["data-clickable-card-url-value"])
    expect(card_url).to include(admin_habitation_path(habitation.id))
    expect(card_url).to include("return_to=/admin/habitations")
    expect(card_url).to include("ownership=all")
    expect(card_url).to include("empreendimento_codigo=name%3AVermont")
    expect(card_url).to include("visualizacao=tabela")
    expect(card_url).to include("back_anchor=habitation_#{habitation.id}")

    get admin_habitation_path(
      habitation.id,
      return_to: "/admin/habitations",
      ownership: "all",
      empreendimento_codigo: "name:Vermont",
      visualizacao: "tabela",
      back_anchor: "habitation_#{habitation.id}"
    )

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    back_link = html.css("a").select { |node| node.text.squish == "Voltar" }.find do |node|
      CGI.unescapeHTML(node["href"].to_s).include?("empreendimento_codigo=")
    end
    expect(back_link).to be_present

    back_href = CGI.unescapeHTML(back_link["href"])
    back_uri = URI.parse(back_href)
    back_params = Rack::Utils.parse_nested_query(back_uri.query)

    expect(back_uri.path).to eq(admin_habitations_path)
    expect(back_params).to include(
      "ownership" => "all",
      "empreendimento_codigo" => "name:Vermont",
      "visualizacao" => "tabela"
    )
    expect(back_uri.fragment).to eq("habitation_#{habitation.id}")
  end

  it "preserva página e card de origem ao abrir, voltar e salvar saindo do imóvel" do
    habitations = (1..11).map do |index|
      create(
        :habitation,
        codigo: "RET-PAGE-#{index.to_s.rjust(2, '0')}",
        titulo_anuncio: "Imóvel paginado #{index}",
        categoria: "Casa em Condomínio",
        status: "Venda"
      ).tap do |habitation|
        habitation.address.update!(
          logradouro: "Rua Página",
          numero: index.to_s,
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC"
        )
      end
    end
    target = habitations.last
    page_path = admin_habitations_path(
      ownership: "all",
      page: 2,
      per_page: 10,
      sort: "codigo",
      direction: "asc"
    )

    get page_path

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    card_link = html.at_css(%([data-clickable-card-url-value*="/admin/habitations/#{target.id}"]))
    expect(card_link).to be_present
    card_url = CGI.unescapeHTML(card_link["data-clickable-card-url-value"])
    expect(card_url).to include("return_to=/admin/habitations")
    expect(card_url).to include("page=2")
    expect(card_url).to include("per_page=10")
    expect(card_url).to include("sort=codigo")
    expect(card_url).to include("direction=asc")
    expect(card_url).to include("back_anchor=habitation_#{target.id}")

    get admin_habitation_path(
      target.id,
      return_to: "/admin/habitations",
      ownership: "all",
      page: "2",
      per_page: "10",
      sort: "codigo",
      direction: "asc",
      back_anchor: "habitation_#{target.id}"
    )

    expect(response).to have_http_status(:ok)
    show_html = Nokogiri::HTML(response.body)
    breadcrumb_back_link = show_html.at_css("a.ax-breadcrumb__back")
    expect(breadcrumb_back_link).to be_present
    breadcrumb_back_uri = URI.parse(CGI.unescapeHTML(breadcrumb_back_link["href"]))
    breadcrumb_back_params = Rack::Utils.parse_nested_query(breadcrumb_back_uri.query)
    expect(breadcrumb_back_uri.path).to eq(admin_habitations_path)
    expect(breadcrumb_back_params).to include(
      "ownership" => "all",
      "page" => "2",
      "per_page" => "10",
      "sort" => "codigo",
      "direction" => "asc"
    )
    expect(breadcrumb_back_uri.fragment).to eq("habitation_#{target.id}")

    back_link = show_html.css("a").select { |node| node.text.squish == "Voltar" }.find do |node|
      CGI.unescapeHTML(node["href"].to_s).include?("page=2")
    end
    expect(back_link).to be_present
    back_uri = URI.parse(CGI.unescapeHTML(back_link["href"]))
    back_params = Rack::Utils.parse_nested_query(back_uri.query)
    expect(back_uri.path).to eq(admin_habitations_path)
    expect(back_params).to include(
      "ownership" => "all",
      "page" => "2",
      "per_page" => "10",
      "sort" => "codigo",
      "direction" => "asc"
    )
    expect(back_uri.fragment).to eq("habitation_#{target.id}")

    get edit_admin_habitation_path(
      target.id,
      return_to: "/admin/habitations",
      ownership: "all",
      page: "2",
      per_page: "10",
      sort: "codigo",
      direction: "asc",
      back_anchor: "habitation_#{target.id}"
    )
    expect(response).to have_http_status(:ok)
    edit_html = Nokogiri::HTML(response.body)
    edit_breadcrumb_back_link = edit_html.at_css("a.ax-breadcrumb__back")
    expect(edit_breadcrumb_back_link).to be_present
    edit_breadcrumb_back_uri = URI.parse(CGI.unescapeHTML(edit_breadcrumb_back_link["href"]))
    edit_breadcrumb_back_params = Rack::Utils.parse_nested_query(edit_breadcrumb_back_uri.query)
    expect(edit_breadcrumb_back_uri.path).to eq(admin_habitations_path)
    expect(edit_breadcrumb_back_params).to include(
      "ownership" => "all",
      "page" => "2",
      "per_page" => "10",
      "sort" => "codigo",
      "direction" => "asc"
    )
    expect(edit_breadcrumb_back_uri.fragment).to eq("habitation_#{target.id}")

    authenticity_token =
      edit_html.at_css(%(input[name="authenticity_token"]))&.[]("value") ||
      edit_html.at_css(%(meta[name="csrf-token"]))&.[]("content")
    expect(authenticity_token).to be_present

    patch admin_habitation_path(target.id), params: {
      authenticity_token: authenticity_token,
      return_to: "/admin/habitations",
      ownership: "all",
      page: "2",
      per_page: "10",
      sort: "codigo",
      direction: "asc",
      back_anchor: "habitation_#{target.id}",
      save_navigation: "exit",
      habitation: {
        titulo_anuncio: "Imóvel paginado atualizado",
        address_attributes: {
          id: target.address.id,
          logradouro: "Rua Página",
          numero: target.address.numero,
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC"
        }
      }
    }, headers: { "X-CSRF-Token" => authenticity_token }

    expect(response).to have_http_status(:found)
    redirect_uri = URI.parse(response.location)
    redirect_params = Rack::Utils.parse_nested_query(redirect_uri.query)
    expect(redirect_uri.path).to eq(admin_habitations_path)
    expect(redirect_params).to include(
      "ownership" => "all",
      "page" => "2",
      "per_page" => "10",
      "sort" => "codigo",
      "direction" => "asc"
    )
    expect(redirect_uri.fragment).to eq("habitation_#{target.id}")
  end

  it "restaura o último filtro do catálogo ao voltar para imóveis sem query string" do
    habitation = create(
      :habitation,
      codigo: "RET-SESSION-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com filtro persistido",
      nome_empreendimento: "Vermont",
      categoria: "Apartamento",
      status: "Venda"
    )
    filtered_path = admin_habitations_path(
      ownership: "all",
      empreendimento_codigo: "name:Vermont",
      visualizacao: "tabela"
    )

    get filtered_path
    expect(response).to have_http_status(:ok)

    get admin_habitation_path(habitation)
    expect(response).to have_http_status(:ok)

    get admin_habitations_path

    expect(response).to redirect_to(filtered_path)
  end

  it "restaura o último filtro quando a navegação volta para imóveis só com parâmetros neutros" do
    habitation = create(
      :habitation,
      codigo: "RET-NEUTRAL-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com filtro persistido por navegação",
      nome_empreendimento: "Vermont",
      categoria: "Apartamento",
      status: "Venda"
    )
    filtered_path = admin_habitations_path(
      ownership: "all",
      empreendimento_codigo: "name:Vermont"
    )

    get filtered_path
    expect(response).to have_http_status(:ok)

    get admin_habitation_path(habitation)
    expect(response).to have_http_status(:ok)

    get admin_habitations_path(ownership: "all")

    expect(response).to redirect_to(filtered_path)
  end

  it "não restaura o filtro salvo quando a navegação informa uma página específica" do
    create(
      :habitation,
      codigo: "RET-PAGE-SESSION-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com filtro salvo",
      nome_empreendimento: "Vermont",
      categoria: "Apartamento",
      status: "Venda"
    )
    filtered_path = admin_habitations_path(ownership: "all", empreendimento_codigo: "name:Vermont")

    get filtered_path
    expect(response).to have_http_status(:ok)

    get admin_habitations_path(ownership: "all", page: 2)

    expect(response).to have_http_status(:ok)
  end

  it "limpa o último filtro do catálogo quando o usuário pede para limpar filtros" do
    create(
      :habitation,
      codigo: "RET-CLEAR-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com filtro para limpar",
      nome_empreendimento: "Vermont"
    )
    filtered_path = admin_habitations_path(ownership: "all", empreendimento_codigo: "name:Vermont")

    get filtered_path
    expect(response).to have_http_status(:ok)

    get admin_habitations_path(ownership: "all", clear_filters: "1")
    expect(response).to redirect_to(admin_habitations_path(ownership: "all"))

    get admin_habitations_path
    expect(response).to have_http_status(:ok)
  end

  it "mantem o último filtro salvo na sessão dentro de um payload pequeno" do
    long_query = "x" * 500
    many_amenities = Array.new(30) { |index| "Característica #{index}" }

    get admin_habitations_path(ownership: "all", q: long_query, amenities: many_amenities)

    expect(response).to have_http_status(:ok)
    filter_key = session.keys.find { |key| key.to_s.start_with?("admin_habitations_last_filter:") }
    saved_filter = session.fetch(filter_key)

    expect(saved_filter.fetch("q").length).to eq(Admin::HabitationsController::HABITATIONS_FILTER_SESSION_MAX_VALUE_LENGTH)
    expect(saved_filter.fetch("amenities").length).to eq(Admin::HabitationsController::HABITATIONS_FILTER_SESSION_MAX_ARRAY_ITEMS)
  end

  it "remove filtros vazios do retorno para manter a URL do cadastro enxuta" do
    habitation = create(:habitation, codigo: "RET-LIMPO-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel com retorno limpo")
    noisy_return_path = "/admin/habitations?ownership=all&q=#{CGI.escape(habitation.codigo)}&bairro=&status=&dorms%5B%5D=&vagas%5B%5D="
    clean_return_path = admin_habitations_path(ownership: "all", q: habitation.codigo)

    get noisy_return_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(CGI.escapeHTML("#{edit_admin_habitation_path(habitation.id)}?return_to=/admin/habitations&ownership=all&q=#{habitation.codigo}&back_anchor=habitation_#{habitation.id}"))
    expect(response.body).not_to include(CGI.escapeHTML(edit_admin_habitation_path(habitation, return_to: noisy_return_path)))

    get edit_admin_habitation_path(habitation, return_to: noisy_return_path)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(ERB::Util.html_escape(clean_return_path))
    expect(response.body).not_to include(ERB::Util.html_escape(noisy_return_path))
  end

  it "não exibe Netimóveis 2 e Loft na área de portais" do
    get admin_habitations_path

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Publicar Netimoveis 2")
    expect(response.body).not_to include("Publicar Loft")
    expect(response.body).not_to include('value="netimoveis_2"')
    expect(response.body).not_to include('value="loft"')
  end

  it "remove Praia Brava Balneário Camboriú da lista de bairros comerciais" do
    create(:habitation, codigo: "BAIRRO-#{SecureRandom.hex(6)}", bairro_comercial: "Praia Brava Balneário Camboriú")

    get admin_habitations_path

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Praia Brava Balneário Camboriú")
  end

  it "marca cards inativos com classe visual cinza" do
    inactive = create(:habitation, codigo: "INATIVO-#{SecureRandom.hex(6)}", status: "Suspenso", motivo_suspensao: "Validação visual do card", titulo_anuncio: "Imóvel inativo")

    get admin_habitations_path(q: inactive.codigo, status: "Suspenso")

    expect(response).to have_http_status(:ok)
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(inactive.codigo) }
    expect(card).to be_present
    expect(card["class"]).to include("property-card--inactive")
  end

  it "não marca imóvel ativo fora do site como card cinza" do
    internal = create(:habitation, codigo: "INTERNO-#{SecureRandom.hex(6)}", status: "Aluguel", exibir_no_site_flag: false, titulo_anuncio: "Imóvel interno ativo")

    get admin_habitations_path(q: internal.codigo)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Fora site")
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(internal.codigo) }
    expect(card).to be_present
    expect(card["class"]).not_to include("property-card--inactive")
  end

  it "mostra Fora site quando fora do site mesmo com portais ligados" do
    offsite = create(:habitation, codigo: "OFFSITE-#{SecureRandom.hex(6)}", status: "Aluguel",
      exibir_no_site_flag: false, publicar_imovelweb: true, publicar_viva_real_vrsync: true,
      titulo_anuncio: "Aluguel fora do site")

    get admin_habitations_path(q: offsite.codigo)

    expect(response).to have_http_status(:ok)
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(offsite.codigo) }
    expect(card).to be_present
    expect(card.text).to include("Fora site")
  end

  it "não mostra Fora site quando o imóvel está no site" do
    onsite = create(:habitation, codigo: "ONSITE-#{SecureRandom.hex(6)}", status: "Aluguel",
      exibir_no_site_flag: true, titulo_anuncio: "Aluguel no site")

    get admin_habitations_path(q: onsite.codigo)

    expect(response).to have_http_status(:ok)
    card = Nokogiri::HTML(response.body).css(".ax-property-card").find { |node| node.text.include?(onsite.codigo) }
    expect(card).to be_present
    expect(card.text).not_to include("Fora site")
  end

  it "limpa filtros do estado vazio voltando para Todos os imóveis" do
    get admin_habitations_path(ownership: "mine", q: "sem-resultado-#{SecureRandom.hex(8)}")

    expect(response).to have_http_status(:ok)

    document = Nokogiri::HTML(response.body)
    clear_link = document.at_css(".ax-property-empty a.ax-btn")

    expect(response.body).to include("Nenhum imóvel encontrado")
    expect(clear_link.text).to include("Limpar filtros")
    expect(clear_link["href"]).to eq(admin_habitations_path(ownership: "all", clear_filters: "1"))
  end

  it "renderiza controles compactos do catálogo para mobile sem remover o bloco desktop" do
    create(:habitation, codigo: "MOBILE-CATALOG-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel para controles mobile")

    get admin_habitations_path(ownership: "all", min_price: "1400000", sort: "valor_venda_cents", direction: "asc")

    expect(response).to have_http_status(:ok)

    document = Nokogiri::HTML(response.body)
    mobile_summary = document.at_css(".habitations-mobile-catalog-summary")
    mobile_sort = document.at_css(".habitations-mobile-sort-controls")
    pwa_header = document.at_css(".habitations-pwa-header")
    pwa_sort = document.at_css(".habitations-pwa-sort")
    desktop_heading = document.at_css(".habitations-workspace-heading")

    expect(pwa_header).to be_present
    expect(pwa_sort).to be_present
    expect(pwa_sort.text).to include("Ordenar por")
    expect(pwa_sort.text).to include("Última atividade")
    expect(pwa_sort.text).to include("Código mais recente")
    expect(pwa_sort.text).to include("Categoria")
    expect(pwa_sort.text).to include("Endereço")
    expect(pwa_sort.text).to include("Endereço número")
    expect(pwa_sort.text).to include("Endereço complemento")
    expect(pwa_sort.text).to include("Dormitório")
    expect(pwa_sort.text).to include("Valor venda")
    expect(pwa_sort.text).to include("Valor aluguel")
    expect(pwa_sort.text).to include("Bairro comercial")
    expect(pwa_sort.text).to include("Empreendimento")
    expect(pwa_sort.text).to include("Valor M2 aluguel")
    expect(pwa_sort.text).to include("Valor M2 venda")
    expect(pwa_sort.text).to include("Valor total aluguel")
    active_value_sort_link = pwa_sort.css("a").find { |link| link.text.include?("Valor venda") }
    expect(active_value_sort_link["href"]).to include("sort=valor_venda_cents")
    expect(active_value_sort_link["href"]).to include("direction=desc")
    expect(pwa_sort.at_css("[data-action*='ax-dropdown#toggle']")).to be_present
    expect(mobile_summary.text).to include("total")
    expect(mobile_summary.text).to include("filtrados")
    expect(mobile_summary.text.index("total")).to be < mobile_summary.text.index("filtrados")
    expect(mobile_summary.at_css(".habitations-mobile-catalog-summary__item")).to be_nil
    expect(mobile_sort.text).to include("Ordenar:")
    expect(mobile_sort.at_css("[data-controller='ax-dropdown']")).to be_present
    expect(mobile_sort.at_css("[data-action*='ax-dropdown#toggle']")).to be_present
    expect(mobile_sort.at_css("[data-ax-dropdown-target='menu']")).to be_present
    expect(desktop_heading.text).to include("Catálogo operacional")

    get admin_habitations_path(ownership: "all", min_price: "1400000", sort: "valor_venda_cents", direction: "desc")

    expect(response).to have_http_status(:ok)

    sort_toggle_links = Nokogiri::HTML(response.body).css("a[title='Ordenar crescente']")
    expect(sort_toggle_links).not_to be_empty
    sort_toggle_links.each do |link|
      expect(link["href"]).to include("sort=valor_venda_cents")
      expect(link["href"]).to include("direction=asc")
      expect(link["href"]).not_to include("direction=desc")
    end

    active_sort_links = Nokogiri::HTML(response.body).css("a.habitations-command-menu__item.is-active").select { |link| link.text.include?("Valor venda") }
    expect(active_sort_links).not_to be_empty
    active_sort_links.each do |link|
      expect(link["href"]).to include("sort=valor_venda_cents")
      expect(link["href"]).to include("direction=asc")
      expect(link["href"]).not_to include("direction=desc")
    end
  end

  it "abas PWA preservam os filtros aplicados e trocam só o recorte da aba" do
    get admin_habitations_path(
      ownership: "all",
      status: "Venda",
      q: "termo antigo",
      empreendimento_codigo: ["name:Vermont"],
      min_price: "1400000",
      visualizacao: "cards"
    )

    expect(response).to have_http_status(:ok)

    tabs = Nokogiri::HTML(response.body).css(".habitations-pwa-tab").each_with_object({}) do |link, memo|
      memo[link.at_css(".habitations-pwa-tab__label").text.squish] = link["href"]
    end

    preserved = {
      q: "termo antigo",
      empreendimento_codigo: ["name:Vermont"],
      min_price: "1400000",
      visualizacao: "cards"
    }

    expect(tabs.fetch("Venda")).to eq(admin_habitations_path(preserved.merge(ownership: "all", status: "Venda")))
    expect(tabs.fetch("Locação")).to eq(admin_habitations_path(preserved.merge(ownership: "all", status: "Aluguel")))
    expect(tabs.fetch("Todos")).to eq(admin_habitations_path(preserved.merge(ownership: "all", status: "")))
    expect(tabs.fetch("Meus")).to eq(admin_habitations_path(preserved.merge(ownership: "mine", status: "")))
    expect(tabs.fetch("Oportunidades")).to eq(admin_habitations_path(preserved.merge(ownership: "all", status: "", scope: "oportunidade")))
  end

  it "exibe o escopo Meus/Todos no desktop com o rótulo do cabeçalho coerente" do
    agent = create(:admin_user, email: "agent-scope-#{SecureRandom.hex(6)}@salute.test")
    agent.update!(profile: default_agent_profile)
    sign_out admin
    sign_in agent

    get admin_habitations_path(ownership: "mine", cidade: "Balneário Camboriú")

    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    pills = document.css(".habitations-workspace-scopebar .habitations-view-toggle__item").to_h do |link|
      [link.text.squish, link]
    end

    expect(pills.keys).to include("Meus", "Todos")
    expect(pills.fetch("Meus")["class"]).to include("is-active")
    expect(pills.fetch("Todos")["class"]).not_to include("is-active")
    expect(pills.fetch("Meus")["href"]).to include("ownership=mine")
    expect(pills.fetch("Meus")["href"]).to include("cidade=")
    expect(pills.fetch("Todos")["href"]).to include("ownership=all")
    expect(pills.fetch("Todos")["href"]).to include("cidade=")
    expect(document.at_css(".habitations-workspace-heading__scope").text.squish).to eq("Meus imóveis")

    # status explícito em branco (como a aba Todos do PWA) evita o restore da
    # sessão de filtros ao navegar só com ownership.
    get admin_habitations_path(ownership: "all", status: "")

    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    pills = document.css(".habitations-workspace-scopebar .habitations-view-toggle__item").to_h do |link|
      [link.text.squish, link]
    end

    expect(pills.fetch("Todos")["class"]).to include("is-active")
    expect(document.at_css(".habitations-workspace-heading__scope").text.squish).to eq("Todos")
  end

  it "limpar filtros avançados remove a busca rápida grudada" do
    get filter_inspector_admin_habitations_path(ownership: "all", scope: "oportunidade", dorms_min: "3"),
        headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("2 filtros")

    clear_link = Nokogiri::HTML(response.body).css("a").find { |link| link.text.squish == "Limpar filtros avançados" }

    expect(clear_link).to be_present
    expect(clear_link["href"]).to eq(admin_habitations_path(ownership: "all"))
  end

  it "filtro de empreendimento tolera espaços extras no nome armazenado" do
    spaced_unit = create(
      :habitation,
      tenant: admin.tenant,
      codigo: "DEV-SPACE-UNIT-#{SecureRandom.hex(4)}",
      nome_empreendimento: "Eldorado Biarritz"
    )
    spaced_unit.update_column(:nome_empreendimento, "  Eldorado  Biarritz  ")

    spaced_development = create(
      :habitation,
      tenant: admin.tenant,
      tipo: "Empreendimento",
      codigo: "DEV-SPACE-#{SecureRandom.hex(4)}",
      nome_empreendimento: "Residencial Atlântico"
    )
    spaced_development.update_column(:nome_empreendimento, "  Residencial  Atlântico  ")
    linked_unit = create(
      :habitation,
      tenant: admin.tenant,
      codigo: "DEV-SPACE-LINKED-#{SecureRandom.hex(4)}",
      codigo_empreendimento: spaced_development.codigo
    )

    get admin_habitations_path(
      ownership: "all",
      empreendimento_codigo: ["name:Eldorado Biarritz", "name:Residencial Atlântico"]
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(spaced_unit.codigo)
    expect(response.body).to include(linked_unit.codigo)
  end

  it "renderiza o catálogo em workspace com sidebar global e filtros no inspector" do
    create(:habitation, codigo: "LAYOUT-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel para layout master detail")

    get admin_habitations_path

    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    expect(document.at_css("aside.ax-sidebar")).to be_present
    expect(response.body).to match(%r{<body class="[^"]*\bax-habitations-workspace\b})
    expect(response.body).not_to match(%r{<body class="[^"]*\badmin-drawer-catalog-layout\b})
    expect(response.body).not_to match(%r{<body class="[^"]*\bax-catalog-layout\b})
    expect(response.body).to match(/class="[^"]*\bhabitations-master-detail-layout\b[^"]*"/)
    expect(response.body).to include('data-controller="ax-aside"')
    expect(response.body).to match(/class="[^"]*\bhabitations-detail-pane\b[^"]*"/)
    expect(response.body).to match(/class="[^"]*\bhabitations-master-pane\b[^"]*"/)
    expect(response.body).to include("Filtros do catálogo")
    expect(response.body).to match(/class="[^"]*\bhabitations-inspector-rail\b[^"]*"/)
    expect(response.body).to include('data-action="click-&gt;ax-aside#toggle"')
    expect(response.body).not_to include("PROPERTY_QUERY")
    expect(response.body).not_to include(">Inspector<")
  end

  it "mantém a busca do catálogo PWA por ação explícita" do
    get admin_habitations_path(ownership: "all")

    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    form = document.at_css("form.habitations-pwa-search")
    input = form.at_css("input[name='q']")
    submit = form.at_css("button.habitations-pwa-search__submit")

    expect(form["data-controller"].to_s).not_to include("pwa-habitation-search")
    expect(input["data-action"].to_s).not_to include("input->")
    expect(submit["type"]).to eq("submit")
    expect(submit["aria-label"]).to eq("Buscar imóveis")
  end

  it "preserva os filtros aplicados ao pesquisar no catálogo PWA" do
    get admin_habitations_path(
      ownership: "mine",
      status: "Aluguel",
      empreendimento_codigo: ["name:Montreal"],
      min_price: "500000",
      categoria: ["Apartamento"],
      dorms_min: "1",
      dorms_max: "1",
      visualizacao: "grade"
    )

    expect(response).to have_http_status(:ok)
    form = Nokogiri::HTML(response.body).at_css("form.habitations-pwa-search")
    hidden_fields = form.css("input[type='hidden']").map { |input| [input["name"], input["value"]] }

    expect(hidden_fields).to include(["ownership", "mine"])
    expect(hidden_fields).to include(["status", "Aluguel"])
    expect(hidden_fields).to include(["visualizacao", "grade"])
    expect(hidden_fields).to include(["empreendimento_codigo[]", "name:Montreal"])
    expect(hidden_fields).to include(["min_price", "500000"])
    expect(hidden_fields).to include(["categoria[]", "Apartamento"], ["dorms_min", "1"], ["dorms_max", "1"])
  end

  it "não carrega Venda da sessão quando a navegação PWA pede status limpo" do
    agent = create(:admin_user, email: "agent-clear-status-#{SecureRandom.hex(6)}@salute.test")
    agent.update!(profile: default_agent_profile)
    sale = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Venda", codigo: "PWA-SESSION-VENDA")
    rental = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Aluguel", codigo: "PWA-SESSION-ALUGUEL")
    sign_out admin
    sign_in agent

    get admin_habitations_path(ownership: "all", status: "Venda", q: "PWA-SESSION")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(sale.codigo)
    expect(response.body).not_to include(rental.codigo)

    get admin_habitations_path(ownership: "all", status: "")

    expect(response).to have_http_status(:ok)
    expect(response).not_to redirect_to(admin_habitations_path(ownership: "all", status: "Venda", q: "PWA-SESSION"))
    expect(response.body).to include(sale.codigo)
    expect(response.body).to include(rental.codigo)
  end

  it "não carrega Venda da sessão ao aplicar outro filtro sem status" do
    agent = create(:admin_user, email: "agent-clear-filter-status-#{SecureRandom.hex(6)}@salute.test")
    agent.update!(profile: default_agent_profile)
    sale = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Venda", codigo: "PWA-FILTER-VENDA", nome_empreendimento: "Vermont")
    rental = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Aluguel", codigo: "PWA-FILTER-ALUGUEL", nome_empreendimento: "Vermont")
    sign_out admin
    sign_in agent

    get admin_habitations_path(ownership: "all", status: "Venda", q: "PWA-FILTER")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(sale.codigo)
    expect(response.body).not_to include(rental.codigo)

    get admin_habitations_path(ownership: "all", empreendimento_codigo: "name:Vermont")

    expect(response).to have_http_status(:ok)
    expect(response).not_to redirect_to(admin_habitations_path(ownership: "all", empreendimento_codigo: "name:Vermont", status: "Venda"))
    expect(response.body).to include(sale.codigo)
    expect(response.body).to include(rental.codigo)
    expect(response.body).not_to include("Status: Venda")
  end

  it "busca direta de corretor encontra imóvel do catálogo mesmo vindo de Meus imóveis" do
    broker_profile = default_agent_profile
    broker = create(:admin_user, profile: broker_profile, name: "Corretor Busca")
    other_broker = create(:admin_user, profile: broker_profile, name: "Outro Captador")
    own_property = create(:habitation, admin_user: broker, codigo: "OWN-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel próprio do corretor")
    catalog_property = create(:habitation, admin_user: other_broker, codigo: "CAT-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel encontrado por código direto")

    sign_out admin
    sign_in broker

    get admin_habitations_path(ownership: "mine", q: catalog_property.codigo)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(catalog_property.titulo_anuncio)
    expect(response.body).not_to include(own_property.titulo_anuncio)

    get admin_habitations_path(ownership: "mine", codigo: catalog_property.codigo)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(catalog_property.titulo_anuncio)
    expect(response.body).not_to include(own_property.titulo_anuncio)
  end

  it "busca por código encontra o imóvel mesmo com filtros ativos incompatíveis" do
    target = create(:habitation, codigo: "4382", status: "Aluguel", categoria: "Casa", titulo_anuncio: "Porto dos Sonhos")
    filtered = create(:habitation, status: "Venda", categoria: "Apartamento", titulo_anuncio: "Apartamento filtrado")

    get admin_habitations_path(ownership: "all", q: target.codigo, status: "Venda", categoria: "Apartamento")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(target.titulo_anuncio)
    expect(response.body).not_to include(filtered.titulo_anuncio)
  end

  it "prioriza empreendimento correspondente antes de imóveis que só citam o termo na descrição" do
    code_suffix = SecureRandom.hex(6)
    search_term = "Rooftop #{code_suffix}"
    exact_development = create(
      :habitation,
      codigo: "DEV-ROOF-#{code_suffix}",
      tipo: "Empreendimento",
      status: "Venda",
      categoria: "Empreendimento",
      nome_empreendimento: search_term
    )
    exact_unit = create(
      :habitation,
      codigo: "UNIT-ROOF-#{code_suffix}",
      status: "Venda",
      categoria: "Apartamento",
      nome_empreendimento: search_term,
      codigo_empreendimento: exact_development.codigo,
      titulo_anuncio: "Apartamento no #{search_term}"
    )
    generic_match = create(
      :habitation,
      codigo: "GENERIC-ROOF-#{code_suffix}",
      status: "Venda",
      categoria: "Apartamento",
      nome_empreendimento: "Outro prédio",
      titulo_anuncio: "Apartamento #{search_term}",
      descricao_web: "Condomínio com área de lazer e #{search_term} panorâmico."
    )

    get admin_habitations_path(ownership: "all", status: "Venda", q: search_term)

    expect(response).to have_http_status(:ok)
    cards = Nokogiri::HTML(response.body).css(".ax-property-card").map(&:text).map(&:squish)
    exact_index = cards.index { |text| text.include?(exact_unit.codigo) }
    generic_index = cards.index { |text| text.include?(generic_match.codigo) }

    expect(cards.join(" ")).to include(exact_unit.codigo)
    expect(cards.join(" ")).to include(generic_match.codigo)
    expect(exact_index).to be < generic_index
  end

  it "renderiza filtros rápidos dentro do inspector de filtros do catálogo" do
    get filter_inspector_admin_habitations_path(scope: "frente_mar"), headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Filtros rápidos")
    expect(response.body).to match(/class="[^"]*\bhabitations-scope-strip--inspector\b[^"]*"/)
    expect(response.body).to include("Frente Mar")
    expect(response.body).to include("is-active")
  end

  it "não recolhe o inspector ao limpar filtros do catálogo" do
    get filter_inspector_admin_habitations_path(scope: "frente_mar"), headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)

    clear_link = Nokogiri::HTML.fragment(response.body).css("a").find { |node| node.text.squish == "Limpar" }
    expect(clear_link).to be_present
    expect(clear_link["href"]).to include("clear_filters=1")
    expect(clear_link["data-turbo-frame"]).to eq("_top")
    expect(clear_link["data-action"].to_s).not_to include("ax-aside#collapse")
  end

  it "exibe os status comerciais da conta no filtro do catálogo para corretor" do
    agent = create(:admin_user, email: "agent-statuses-#{SecureRandom.hex(6)}@salute.test")
    agent.update!(profile: default_agent_profile)
    create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Status operacional personalizado", codigo: "STATUS-FILTER-#{SecureRandom.hex(6)}")
    sign_out admin
    sign_in agent

    get filter_inspector_admin_habitations_path, headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    expected_statuses = ["Todos"] + Profile.habitation_search_status_options_for(agent.tenant)
    expected_statuses.each do |status|
      expect(response.body).to include(status)
    end
    status_select = Nokogiri::HTML.fragment(response.body).at_css("select[name='status[]']")
    status_options = status_select.css("option").map(&:text)
    selected_status_options = status_select.css("option[selected]").map(&:text)

    expect(status_options).to eq(expected_statuses)
    expect(selected_status_options).to eq(["Todos"])
  end

  it "permite corretor filtrar status comercial inativo canônico no catálogo" do
    agent = create(:admin_user, email: "agent-inactive-status-#{SecureRandom.hex(6)}@salute.test")
    agent.update!(profile: default_agent_profile)
    sale = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Venda", codigo: "STATUS-VENDA-#{SecureRandom.hex(6)}")
    pending = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Pendente", codigo: "STATUS-PEND-#{SecureRandom.hex(6)}")
    sign_out admin
    sign_in agent

    get admin_habitations_path(status: ["Pendente"], ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(pending.codigo)
    expect(response.body).not_to include(sale.codigo)
    expect(response.body).to include("Status: Pendente")
  end

  it "permite corretor selecionar Todos para incluir status comerciais inativos" do
    agent = create(:admin_user, email: "agent-all-statuses-#{SecureRandom.hex(6)}@salute.test")
    agent.update!(profile: default_agent_profile)
    suspended = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Suspenso", motivo_suspensao: "Teste do filtro", codigo: "STATUS-ALL-SUSP-#{SecureRandom.hex(6)}")
    sign_out admin
    sign_in agent

    get admin_habitations_path(status: ["Todos"], ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(suspended.codigo)
    expect(response.body).not_to include("Status: Todos")
  end

  it "restringe Todos e status forçado aos status comerciais permitidos no perfil" do
    agent = create(:admin_user, email: "agent-limited-statuses-#{SecureRandom.hex(6)}@salute.test")
    profile = default_agent_profile
    permissions = profile.permissions.deep_dup
    permissions["imoveis"][Profile::HABITATION_SEARCH_STATUSES_PERMISSION_KEY] = ["Venda"]
    profile.update!(permissions: permissions)
    agent.update!(profile: profile)
    sale = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Venda", codigo: "STATUS-LIMIT-VENDA-#{SecureRandom.hex(6)}")
    suspended = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Suspenso", motivo_suspensao: "Teste do filtro", codigo: "STATUS-LIMIT-SUSP-#{SecureRandom.hex(6)}")
    sign_out admin
    sign_in agent

    get admin_habitations_path(status: ["Todos"], ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(sale.codigo)
    expect(response.body).not_to include(suspended.codigo)

    get admin_habitations_path(status: ["Suspenso"], ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(sale.codigo)
    expect(response.body).not_to include(suspended.codigo)
  end

  it "não amplia resultado quando corretor força status comercial personalizado na URL" do
    agent = create(:admin_user, email: "agent-forged-status-#{SecureRandom.hex(6)}@salute.test")
    agent.update!(profile: default_agent_profile)
    sale = create(:habitation, tenant: agent.tenant, admin_user: agent, status: "Venda", codigo: "STATUS-VENDA-#{SecureRandom.hex(6)}")
    custom = build(:habitation, tenant: agent.tenant, admin_user: agent, status: "Vendido reservado personalizado", codigo: "STATUS-CUSTOM-#{SecureRandom.hex(6)}")
    custom.save!(validate: false)
    sign_out admin
    sign_in agent

    get admin_habitations_path(status: [custom.status], ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(sale.codigo)
    expect(response.body).not_to include(custom.codigo)
  end

  it "renderiza filtros solicitados como multiselect no catálogo" do
    get filter_inspector_admin_habitations_path, headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    fragment = Nokogiri::HTML.fragment(response.body)

    %w[
      empreendimento_codigo[]
      corretor_id[]
      status[]
      categoria[]
      cidade[]
      bairro_comercial[]
      situacao[]
    ].each do |name|
      select = fragment.at_css("select[name='#{name}']")
      expect(select).to be_present
      expect(select["multiple"]).to be_present
    end
  end

  it "renderiza filtros administrativos de modelo de publicação dos portais no catálogo" do
    get filter_inspector_admin_habitations_path, headers: turbo_frame_headers

    expect(response).to have_http_status(:ok)
    fragment = Nokogiri::HTML.fragment(response.body)

    {
      "tipo_publicacao_imovelweb_2" => ["Simples", "Destaque", "Super Destaque"],
      "destaque_chaves_na_mao" => ["Sim", "Não"],
      "modelo_casa_mineira" => ["Simples", "Destaque", "Home Destaque"],
      "tipo_publicacao_imovelweb" => ["Simples", "Destaque", "Super Destaque"],
      "tipo_publicacao_viva_real" => ["Padrão", "Destaque", "Super Destaque", "Destaque Superior", "Destaque Exclusivo", "Destaque Triplo"]
    }.each do |name, expected_options|
      select = fragment.at_css("select[name='#{name}']")
      expect(select).to be_present
      expect(select.css("option").map(&:text)).to include(*expected_options)
    end
  end

  it "filtra imóveis pelos modelos de publicação dos portais administrativos" do
    matching = create(
      :habitation,
      codigo: "PORTAL-MODELO-MATCH",
      tipo_publicacao_imovelweb_2: "Destaque",
      destaque_chaves_na_mao: "sim",
      modelo_casa_mineira: "home_destaque",
      tipo_publicacao_imovelweb: "super_destaque",
      tipo_publicacao_viva_real: "destaque_superior"
    )
    create(
      :habitation,
      codigo: "PORTAL-MODELO-FORA",
      tipo_publicacao_imovelweb_2: "simples",
      destaque_chaves_na_mao: "nao",
      modelo_casa_mineira: "simples",
      tipo_publicacao_imovelweb: "destaque",
      tipo_publicacao_viva_real: "padrao"
    )

    get admin_habitations_path, params: {
      tipo_publicacao_imovelweb_2: "destaque",
      destaque_chaves_na_mao: "sim",
      modelo_casa_mineira: "home_destaque",
      tipo_publicacao_imovelweb: "super_destaque",
      tipo_publicacao_viva_real: "destaque_superior"
    }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(matching.codigo)
    expect(response.body).not_to include("PORTAL-MODELO-FORA")
    expect(response.body).to include("Imovelweb 2: Destaque")
    expect(response.body).to include("Destaque Chaves na Mão: Sim")
    expect(response.body).to include("Casa Mineira: Home Destaque")
    expect(response.body).to include("Imovelweb: Super Destaque")
    expect(response.body).to include("Viva Real VRSync: Destaque Superior")
  end

  it "permite selecionar Todos para incluir inclusive imóveis suspensos" do
    suspended = create(:habitation, status: "Suspenso", motivo_suspensao: "Teste do filtro", codigo: "STATUS-TODOS-SUSPENSO")

    get admin_habitations_path, params: { status: ["Todos"] }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(suspended.codigo)
    expect(response.body).not_to include("Status: Todos")
  end

  it "permite selecionar e combinar mais de um status no catálogo" do
    sale = create(:habitation, status: "Venda", codigo: "MULTI-STATUS-VENDA")
    suspended = create(:habitation, status: "Suspenso", motivo_suspensao: "Teste do filtro", codigo: "MULTI-STATUS-SUSPENSO")
    create(:habitation, status: "Pendente", codigo: "MULTI-STATUS-FORA")

    get admin_habitations_path, params: { status: ["Venda", "Suspenso"] }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(sale.codigo)
    expect(response.body).to include(suspended.codigo)
    expect(response.body).not_to include("MULTI-STATUS-FORA")
    expect(response.body).to include("Status: Venda, Suspenso")
  end

  it "não mantém filtro de status antigo quando corretor troca o texto da busca" do
    broker = create(:admin_user, profile: default_agent_profile, name: "Corretor Busca")
    sale = create(
      :habitation,
      tenant: broker.tenant,
      admin_user: broker,
      status: "Venda",
      codigo: "BROKER-BUSCA-VENDA",
      titulo_anuncio: "Apartamento Aurora disponível"
    )
    sold = create(
      :habitation,
      tenant: broker.tenant,
      admin_user: broker,
      status: "Vendido terceiros",
      valor_vendido_terceiros_cents: 900_000_00,
      codigo: "BROKER-BUSCA-VENDIDO",
      titulo_anuncio: "Apartamento Aurora vendido"
    )

    sign_in broker

    get admin_habitations_path(q: "Vila Serena", status: "Venda")
    expect(response).to have_http_status(:ok)

    get admin_habitations_path(q: "Aurora")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(sale.codigo)
    expect(response.body).not_to include("Status: Venda")
  end

  it "não aplica a restrição padrão de disponibilidade do corretor para administradores" do
    suspended = create(
      :habitation,
      status: "Suspenso",
      motivo_suspensao: "Teste admin",
      codigo: "ADMIN-TODOS-SUSPENSO"
    )

    get admin_habitations_path(q: "ADMIN-TODOS", status: "Todos")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(suspended.codigo)
  end

  it "mantém o modal de exportação fora do preloader de navegação global" do
    export = admin.habitation_exports.create!(
      status: "completed",
      progress: 100,
      filename: "imoveis_exportacao_teste.csv",
      fields: %w[codigo categoria],
      source_ids: [],
      col_sep: ";",
      record_count: 0
    )
    export.file.attach(io: StringIO.new("Referencia\n"), filename: export.filename, content_type: "text/csv; charset=utf-8")

    get admin_habitations_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="habitationsExportModal"')
    expect(response.body.scan('data-admin-navigation-ignore="true"').size).to be >= 2
    expect(response.body).to include('data-turbo="false"')
    expect(response.body).to include('download="imoveis_exportacao_teste.csv"')
    expect(response.body).to include('data-controller="ax-async-download"')
    expect(response.body).to include('data-action="ax-async-download#download"')
    html = Nokogiri::HTML(response.body)
    modal = html.at_css("#habitationsExportModal")
    progress = modal.at_css("progress.ax-progress__bar[data-habitation-export-target='progressBar']")
    expect(modal.css("[style]")).to be_empty
    expect(progress).to be_present
    expect(progress["value"]).to eq("0.0")
    expect(progress["max"]).to eq("100")
    expect(modal.at_css(".habitations-export-recent-item__filename").text).to eq("imoveis_exportacao_teste.csv")
  end

  it "inicia a exportação CSV assíncrona e lista o progresso no modal" do
    habitation = create(:habitation, codigo: "ASYNC-CSV-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel para exportação assíncrona")

    expect do
      post export_admin_habitations_path(format: :json),
           params: { fields: %w[codigo categoria], data_format: "csv_semicolon", q: habitation.codigo },
           headers: { "ACCEPT" => "application/json" }
    end.to change(HabitationExport, :count).by(1)
      .and change(DataExportAuditLog, :count).by(1)

    export = HabitationExport.last
    payload = JSON.parse(response.body)

    expect(response).to have_http_status(:ok)
    expect(payload).to include(
      "id" => export.id,
      "filename" => export.filename,
      "status" => "pending",
      "progress" => 0,
      "record_count" => 1,
      "ready" => false
    )
    expect(payload["download_url"]).to be_nil

    get exports_admin_habitations_path(format: :json), headers: { "ACCEPT" => "application/json" }

    list_payload = JSON.parse(response.body)
    expect(response).to have_http_status(:ok)
    expect(list_payload.fetch("exports").first).to include(
      "id" => export.id,
      "status" => "pending",
      "progress" => 0,
      "record_count" => 1
    )
  end

  it "abre os relatórios de impressão do menu principal" do
    create(:habitation, codigo: "PRINT-#{SecureRandom.hex(6)}", categoria: "Apartamento", titulo_anuncio: "Imóvel residencial para impressão")
    create(:habitation, codigo: "PRINT-#{SecureRandom.hex(6)}", categoria: "Sala Comercial", titulo_anuncio: "Imóvel comercial para impressão")
    create(:habitation, codigo: "PRINT-#{SecureRandom.hex(6)}", categoria: "Terreno", titulo_anuncio: "Terreno para impressão")

    %w[
      visit_sheet
      capture_sheet_commercial
      capture_sheet_residential
      capture_sheet_land
      photos_sheet
      client_sheet_commercial
      client_sheet_residential
      client_sheet_land
      vitrine_sheet
      sale_rent_total_values
      property_list
      property_list_with_m2
      property_list_by_broker
      property_count_by_broker
    ].each do |report_type|
      get print_admin_habitations_path(report_type: report_type, full_print: "1")

      expect(response).to have_http_status(:ok), "esperava abrir o relatório #{report_type}"
      expect(response.body).to include(Admin::HabitationsController::REPORT_TYPES.fetch(report_type))
    end
  end

  it "agrupa a listagem por corretor pelo captador vinculado mesmo com corretor_nome em branco" do
    broker = create(:admin_user, tenant: admin.tenant, name: "Corretor Fabiano Print")
    other = create(:admin_user, tenant: admin.tenant, name: "Corretora Outra Print")
    mine = create(:habitation, tenant: admin.tenant, corretor_nome: nil)
    mine.broker_assignments.create!(admin_user: broker, role: "captador")
    other_property = create(:habitation, tenant: admin.tenant, corretor_nome: nil)
    other_property.broker_assignments.create!(admin_user: other, role: "captador")

    get print_admin_habitations_path(report_type: "property_list_by_broker", corretor_id: broker.id, full_print: "1")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Corretor: #{broker.name}")
    expect(response.body).to include(mine.codigo)
    expect(response.body).not_to include("Sem corretor")
    expect(response.body).not_to include(other_property.codigo)
  end

  it "resume imóveis por corretor pelo captador vinculado mesmo com corretor_nome em branco" do
    broker = create(:admin_user, tenant: admin.tenant, name: "Corretor Resumo Print")
    property = create(:habitation, tenant: admin.tenant, corretor_nome: nil)
    property.broker_assignments.create!(admin_user: broker, role: "captador")

    get print_admin_habitations_path(report_type: "property_count_by_broker", corretor_id: broker.id, full_print: "1")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(broker.name)
    expect(response.body).not_to include("Sem corretor")
  end

  it "abre a ficha de visita com campos de avaliação e assinatura" do
    habitation = create(
      :habitation,
      codigo: "VISIT-#{SecureRandom.hex(6)}",
      categoria: "Apartamento",
      titulo_anuncio: "Apartamento para visita",
      descricao_web: "Descrição usada na ficha de visita.",
      valor_venda_cents: 1_250_000_00,
      dormitorios_qtd: 3,
      suites_qtd: 1,
      vagas_qtd: 2
    )

    get print_admin_habitations_path(report_type: "visit_sheet", selected_ids: habitation.id.to_s, full_print: "1")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Ficha de visita")
    expect(response.body).to include("VISIT-")
    expect(response.body).to include("Dados do cliente interessado")
    expect(response.body).to include("Avaliação da visita")
    expect(response.body).to include("Assinatura do cliente interessado")
  end

  it "gera uma página por imóvel selecionado sem incluir os demais" do
    selected = create_list(:habitation, 3, tenant: admin.tenant)
    unselected = create(:habitation, tenant: admin.tenant)
    foreign = create(:habitation, tenant: Tenant.create!(name: "Outra conta ficha de visita", slug: "other-visit-sheet"))

    get print_admin_habitations_path(report_type: "visit_sheet", selected_ids: selected.map(&:id) + [foreign.id], full_print: "1")

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.css(".visit-sheet").size).to eq(3)
    expect(doc.css(".visit-sheet__reference strong").map(&:text)).to match_array(selected.map(&:codigo))
    expect(response.body).not_to include(unselected.codigo, foreign.codigo)
    expect(doc.css(".visit-sheet__company").map(&:text).join).to include("Página 1 / 3", "Página 2 / 3", "Página 3 / 3")
  end

  it "gera ficha de visita vazia sem seleção mesmo com imóveis filtrados" do
    habitation = create(:habitation, tenant: admin.tenant)

    get print_admin_habitations_path(report_type: "visit_sheet", codigo: habitation.codigo)

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.css(".visit-sheet").size).to eq(1)
    expect(doc.at_css(".visit-sheet__reference strong").text).to be_blank
    expect(doc.at_css(".visit-sheet__description").text).to be_blank
    expect(response.body).not_to include(habitation.codigo)
  end

  %w[capture_sheet_commercial capture_sheet_residential capture_sheet_land].each do |report_type|
    it "usa a marca Conexão BC e deixa o captador vazio em #{report_type}" do
      admin.tenant.tenant_domains.create!(hostname: "app.conexaobc.com")

      get print_admin_habitations_path(report_type: report_type, full_print: "1")

      expect(response).to have_http_status(:ok)
      header = Nokogiri::HTML(response.body).at_css(".capture-sheet__header")
      expect(header.at_css(".capture-sheet__company strong").text).to eq("Conexão BC")
      expect(header.at_css(".capture-sheet__brand img")["src"]).to include("conexao-bc")
      expect(header.at_css(".capture-sheet__brand-plate")).to be_nil
      captador = header.css(".capture-sheet__field").find { |field| field.text.include?("Nome Captador:") }
      expect(captador.at_css(".capture-sheet__value").text).to be_blank
    end

    it "preserva a identidade e deixa o captador vazio nas outras contas em #{report_type}" do
      setting = LayoutSetting.instance(tenant: admin.tenant)
      setting.logo.attach(io: File.open(Rails.root.join("app/assets/images/brands/conexao-bc.png")), filename: "logo-da-conta.png", content_type: "image/png")

      get print_admin_habitations_path(report_type: report_type, full_print: "1")

      expect(response).to have_http_status(:ok)
      header = Nokogiri::HTML(response.body).at_css(".capture-sheet__header")
      expect(header.at_css(".capture-sheet__brand img")["src"]).to include("logo-da-conta.png")
      expect(header.at_css(".capture-sheet__brand-plate")).to be_nil
      expect(header.at_css(".capture-sheet__company strong").text).not_to eq("Conexão BC")
      captador = header.css(".capture-sheet__field").find { |field| field.text.include?("Nome Captador:") }
      expect(captador.at_css(".capture-sheet__value").text).to be_blank
    end
  end

  it "compartilha a identidade da captação com visita, fotos, cliente e vitrine por conta" do
    create(:habitation, tenant: admin.tenant)
    setting = LayoutSetting.instance(tenant: admin.tenant)
    setting.logo.attach(io: File.open(Rails.root.join("app/assets/images/brands/conexao-bc.png")), filename: "marca-configurada.png", content_type: "image/png")
    profile = PublicSiteProfile.current(tenant: admin.tenant)
    profile.legal_name = "Imobiliária da conta"
    expect(profile.save).to be(true)

    [false, true].each do |conexao|
      admin.tenant.tenant_domains.create!(hostname: "app.conexaobc.com") if conexao
      %w[visit_sheet photos_sheet client_sheet_commercial client_sheet_residential client_sheet_land vitrine_sheet].each do |report_type|
        get print_admin_habitations_path(report_type: report_type, full_print: "1")

        expect(response).to have_http_status(:ok)
        document = Nokogiri::HTML(response.body)
        header = document.at_css(".visit-sheet__header, .report-header")
        expect(header.text).to include(conexao ? "Conexão BC" : "Imobiliária da conta")
        expect(header.at_css(".capture-sheet__brand img")["src"]).to include(conexao ? "conexao-bc" : "marca-configurada.png")
        expect(header.at_css(".visit-sheet__brand-plate")).to be_nil
        expect(header.at_css(".visit-sheet__brand")).to be_nil
        expect(header.at_css(".capture-sheet__brand img")["class"]).to include("capture-sheet__supplied-logo") if conexao
        expect(response.body).to match(/\.capture-sheet__brand\s*\{[^}]*background: #fff;/m)
      end
    end
  end

  it "gera ficha de captação comercial em branco sem atrelar a um imóvel" do
    habitation = create(
      :habitation,
      codigo: "CAP-FILTER-#{SecureRandom.hex(4)}",
      categoria: "Apartamento",
      titulo_anuncio: "Imóvel filtrado para ficha de captação",
      endereco: "Rua Comercial Preenchida",
      salas_qtd: 2,
      banheiros_qtd: 1,
      valor_venda_cents: 950_000_00
    )

    get print_admin_habitations_path(
      report_type: "capture_sheet_commercial",
      selected_ids: habitation.id.to_s,
      codigo: habitation.codigo,
      full_print: "1"
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Ficha de captação")
    expect(response.body).to include("Comercial")
    expect(response.body).to include("Dados do proprietário do imóvel")
    expect(response.body).not_to include(habitation.codigo)
    expect(response.body).not_to include("Rua Comercial Preenchida")
    expect(response.body).not_to include("R$ 950.000,00")
  end

  it "gera ficha de captação residencial em branco sem atrelar a um imóvel" do
    habitation = create(
      :habitation,
      codigo: "CAP-RES-#{SecureRandom.hex(4)}",
      categoria: "Apartamento",
      titulo_anuncio: "Residencial filtrado para ficha de captação",
      endereco: "Rua Residencial Preenchida",
      dormitorios_qtd: 3,
      suites_qtd: 1,
      banheiros_qtd: 2,
      vagas_qtd: 2,
      valor_venda_cents: 1_350_000_00
    )

    get print_admin_habitations_path(
      report_type: "capture_sheet_residential",
      selected_ids: habitation.id.to_s,
      codigo: habitation.codigo,
      full_print: "1"
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Ficha de captação")
    expect(response.body).to include("Residencial")
    expect(response.body).to include("Características do imóvel")
    expect(response.body).to include("Infraestrutura")
    area_column = Nokogiri::HTML(response.body).css(".capture-sheet__columns > div").find do |column|
      column.at_css("h2")&.text == "Área"
    end
    expect(area_column.css(".capture-sheet__field > span:first-child").map(&:text)).to eq(
      ["Privativa:", "Total:", "Dimens. do terreno:", "Topografia:", "Placas:"]
    )
    expect(area_column.css(".capture-sheet__value").last.text).to be_blank
    expect(response.body).not_to include(habitation.codigo)
    expect(response.body).not_to include("Rua Residencial Preenchida")
    expect(response.body).not_to include("R$ 1.350.000,00")
  end

  it "gera ficha de captação de terrenos em branco sem atrelar a um imóvel" do
    habitation = create(
      :habitation,
      codigo: "CAP-LAND-#{SecureRandom.hex(4)}",
      categoria: "Terreno",
      titulo_anuncio: "Terreno filtrado para ficha de captação",
      endereco: "Rua Terreno Preenchida",
      lote: "12",
      quadra: "B",
      area_total_m2: 450,
      dimensoes_terreno: "15 x 30",
      topografia: "Plano",
      face: "Norte",
      valor_venda_cents: 720_000_00,
      tem_placa_flag: true,
      exclusivo_flag: true
    )

    get print_admin_habitations_path(
      report_type: "capture_sheet_land",
      selected_ids: habitation.id.to_s,
      codigo: habitation.codigo,
      full_print: "1"
    )

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Ficha de captação")
    expect(response.body).to include("Terreno")
    expect(response.body).to include("Lote")
    expect(response.body).to include("Infraestrutura")
    expect(response.body).not_to include(habitation.codigo)
    expect(response.body).not_to include("Rua Terreno Preenchida")
    expect(response.body).not_to include("15 x 30")
    expect(response.body).not_to include("R$ 720.000,00")
  end

  it "salva o imóvel completo e libera a captação para o corretor publicar" do
    submitted_at = Time.zone.local(2026, 7, 16, 10, 30, 0)
    old_registration_date = submitted_at - 7.days
    baseline_codigo = (Habitation.highest_numeric_codigo + 100).to_s
    create(:habitation, codigo: baseline_codigo)
    expected_codigo = Habitation.next_automatic_codigo
    intake = create(
      :habitation,
      :broker_intake,
      admin_user: admin,
      codigo: nil,
      intake_status: "submitted_for_admin_review",
      submitted_for_review_at: submitted_at,
      data_cadastro_crm: old_registration_date
    )
    intake.create_address!(
      cep: "88330-000",
      logradouro: "Rua Central",
      numero: "100",
      complemento: "Casa 12",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    intake.autorizacoes_venda.attach(
      io: StringIO.new("autorizacao"),
      filename: "autorizacao.txt",
      content_type: "text/plain"
    )

    patch admin_habitation_path(intake), params: {
      release_to_broker_after_save: "1",
      habitation: {
        titulo_anuncio: "Casa em Condomínio completa pelo administrativo",
        exibir_no_site_flag: "1"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(intake.reload).to have_attributes(
      intake_status: "admin_approved",
      titulo_anuncio: "Casa em Condomínio completa pelo administrativo",
      exibir_no_site_flag: false,
      admin_reviewed_by_id: admin.id
    )
    expect(intake.codigo).to eq(expected_codigo)
    expect(intake.data_cadastro_crm).to eq(submitted_at)
    expect(intake.admin_reviewed_at).to be_present
  end

  it "assume ausência de permuta quando devolve captação para o captador pela ficha completa" do
    intake = create(
      :habitation,
      :broker_intake,
      admin_user: admin,
      codigo: "NO-PERMUTA-#{SecureRandom.hex(6)}",
      intake_status: "submitted_for_admin_review",
      aceita_permuta_flag: false
    )
    intake.update_columns(aceita_permuta_answer: nil, aceita_permuta_flag: false)
    intake.create_address!(
      cep: "88330-000",
      logradouro: "Rua Sem Permuta",
      numero: "100",
      complemento: "Casa 12",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    intake.autorizacoes_venda.attach(
      io: StringIO.new("autorizacao"),
      filename: "autorizacao.txt",
      content_type: "text/plain"
    )

    patch admin_habitation_path(intake), params: {
      release_to_broker_after_save: "1",
      habitation: {
        titulo_anuncio: "Casa sem permuta revisada pelo administrativo"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(intake.reload).to have_attributes(
      intake_status: "admin_approved",
      aceita_permuta_answer: "nao",
      aceita_permuta_flag: false
    )
  end

  it "não remove autorização existente quando devolve para captador com campo de arquivo vazio" do
    intake = create(:habitation, :broker_intake, admin_user: admin, codigo: "AUTH-KEEP-#{SecureRandom.hex(6)}", intake_status: "submitted_for_admin_review")
    intake.create_address!(
      cep: "88330-000",
      logradouro: "Rua Autorização",
      numero: "100",
      complemento: "Casa 14",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    intake.autorizacoes_venda.attach(
      io: StringIO.new("autorizacao existente"),
      filename: "autorizacao-existente.txt",
      content_type: "text/plain"
    )

    patch admin_habitation_path(intake), params: {
      release_to_broker_after_save: "1",
      habitation: {
        titulo_anuncio: "Casa em Condomínio com autorização preservada",
        autorizacoes_venda: [""]
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(intake.reload).to have_attributes(intake_status: "admin_approved")
    expect(intake.autorizacoes_venda).to be_attached
    expect(intake.autorizacoes_venda.attachments.map { |attachment| attachment.filename.to_s }).to include("autorizacao-existente.txt")
  end

  it "salva autorização nova antes de validar devolução para captador" do
    intake = create(:habitation, :broker_intake, admin_user: admin, codigo: "AUTH-NEW-#{SecureRandom.hex(6)}", intake_status: "submitted_for_admin_review")
    intake.create_address!(
      cep: "88330-000",
      logradouro: "Rua Autorização Nova",
      numero: "100",
      complemento: "Casa 15",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    authorization = Rack::Test::UploadedFile.new(
      StringIO.new("autorizacao nova"),
      "text/plain",
      original_filename: "autorizacao-nova.txt"
    )

    patch admin_habitation_path(intake), params: {
      release_to_broker_after_save: "1",
      habitation: {
        titulo_anuncio: "Casa em Condomínio com autorização nova",
        autorizacoes_venda: ["", authorization]
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(intake.reload).to have_attributes(intake_status: "admin_approved")
    expect(intake.autorizacoes_venda).to be_attached
    expect(intake.autorizacoes_venda.attachments.map { |attachment| attachment.filename.to_s }).to include("autorizacao-nova.txt")
  end

  it "salva captação revisada internamente sem exibir no site" do
    intake = create(:habitation, :broker_intake, admin_user: admin, codigo: "INT-#{SecureRandom.hex(6)}", intake_status: "submitted_for_admin_review")
    intake.create_address!(
      cep: "88330-000",
      logradouro: "Rua Interna",
      numero: "200",
      complemento: "Casa 20",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    intake.autorizacoes_venda.attach(
      io: StringIO.new("autorizacao"),
      filename: "autorizacao.txt",
      content_type: "text/plain"
    )

    get edit_admin_habitation_path(intake)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Devolver para captador")
    expect(response.body).to include("Salvar Interno")
    expect(response.body).to include("Salvar e sair")
    expect(response.body).to include("Autorizações de venda")
    expect(response.body).to include("autorizacao.txt")
    expect(response.body).to include("Adicionar arquivos")

    patch admin_habitation_path(intake), params: {
      save_internal_after_save: "1",
      habitation: {
        titulo_anuncio: "Casa em Condomínio salva internamente",
        exibir_no_site_flag: "1"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(intake.reload).to have_attributes(
      intake_status: "internal",
      titulo_anuncio: "Casa em Condomínio salva internamente",
      exibir_no_site_flag: false,
      admin_reviewed_by_id: admin.id
    )
  end

  it "exibe e atualiza o status separado da captação no cadastro completo" do
    intake = create(
      :habitation,
      :broker_intake,
      admin_user: admin,
      codigo: "REV-#{SecureRandom.hex(6)}",
      intake_status: "submitted_for_admin_review"
    )
    intake.create_address!(
      cep: "88330-000",
      logradouro: "Rua Central",
      numero: "100",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    get edit_admin_habitation_path(intake)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Status da captação")
    expect(response.body).to include("Fluxo separado do status comercial.")

    patch admin_habitation_path(intake), params: {
      habitation: {
        intake_status: "returned_to_broker",
        status: "Venda"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(intake.reload).to have_attributes(
      intake_status: "returned_to_broker",
      status: "Venda",
      exibir_no_site_flag: false,
      admin_reviewed_by_id: admin.id
    )
    expect(intake.admin_reviewed_at).to be_present
  end

  it "exibe região foco como decisão sim ou não no cadastro completo" do
    habitation = create(:habitation, codigo: "FOCO-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Região foco?")
    page = Nokogiri::HTML(response.body)
    options = page.css('select[name="habitation[regiao_foco]"] option').map(&:text)
    expect(options).to include("Sim", "Não")
    expect(options).not_to include("Centro")
  end

  it "exibe dados do proprietário vinculado como fonte do cadastro comercial" do
    proprietor = create(
      :proprietor,
      name: "Jeanine",
      email: "jeanine@example.com",
      phone_primary: "47 98868.0402",
      mobile_phone: nil,
      business_phone: nil,
      residential_phone: nil
    )
    habitation = create(
      :habitation,
      proprietor: proprietor,
      proprietario: "Nome legado divergente",
      proprietario_email: "legado@example.com",
      proprietario_celular: "47 99999-0000",
      proprietario_telefone_comercial: nil,
      proprietario_telefone_residencial: nil
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    general_tab = page.at_css("#general")
    expect(general_tab.text).not_to include("Responsável pelo cadastro")
    expect(general_tab.at_css('select[name="habitation[admin_user_id]"]')).to be_nil
    expect(page.at_css('input[type="hidden"][name="habitation[proprietor_id]"]')).to be_present
    expect(page.at_css('input[type="hidden"][name="habitation[proprietario]"]')).to be_present
    expect(response.body).to include("Jeanine")
    expect(response.body).to include("jeanine@example.com")
    expect(response.body).to include("55 (47) 98868-0402")
    expect(page.text).not_to include("Nome legado divergente")
  end

  it "não substitui o proprietário da unidade pelo proprietário do empreendimento vinculado" do
    development_proprietor = create(:proprietor, name: "Embraed Empreendimentos", vista_code: "14")
    unit_proprietor = create(:proprietor, name: "Marcelo", vista_code: "24518")
    development = create(
      :habitation,
      tipo: "Empreendimento",
      categoria: "Empreendimento",
      codigo: "EMP-#{SecureRandom.hex(4)}",
      proprietor: development_proprietor
    )
    habitation = create(
      :habitation,
      codigo_empreendimento: development.codigo,
      proprietor: unit_proprietor,
      proprietario: "Marcelo",
      proprietario_codigo: "24518",
      proprietario_celular: "47 99289-8305"
    )
    habitation.update_columns(
      proprietor_id: unit_proprietor.id,
      proprietario: "Marcelo",
      proprietario_codigo: "24518"
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    proprietor_input = page.at_css('input[type="hidden"][name="habitation[proprietor_id]"]')
    expect(proprietor_input["value"]).to eq(unit_proprietor.id.to_s)
    expect(page.at_css('[data-habitation-owner-selector-target="name"]').text).to eq("Marcelo")
    expect(page.at_css('[data-habitation-owner-selector-target="name"]').text).not_to include("Vista")
  end

  it "mantém classificação de fotos visível para o administrativo" do
    habitation = create(:habitation, codigo: "FOTO-ADM-#{SecureRandom.hex(6)}")

    get modal_admin_habitation_media_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Classificação das fotos")
    Habitation::FOTO_CLASSIFICACAO.each do |classification|
      expect(response.body).to include(classification)
    end
    expect(response.body).not_to include("Amadoras")
  end

  it "não remove fotos existentes quando o formulário envia upload vazio" do
    habitation = create(:habitation, codigo: "FOTO-KEEP-#{SecureRandom.hex(6)}", titulo_anuncio: "Título antigo")
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "101",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    habitation.photos.attach(
      io: StringIO.new("foto existente"),
      filename: "existente.jpg",
      content_type: "image/jpeg"
    )

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: "Título sem trocar foto",
        photos: [""]
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload.titulo_anuncio).to eq("Título sem trocar foto")
    expect(habitation.photos.attachments.size).to eq(1)
    expect(habitation.photos.attachments.first.filename.to_s).to eq("existente.jpg")
  end

  it "adiciona novas fotos sem substituir fotos anexadas existentes" do
    habitation = create(:habitation, codigo: "FOTO-APPEND-#{SecureRandom.hex(6)}", titulo_anuncio: "Título antigo")
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "104",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    habitation.photos.attach(
      io: StringIO.new("foto existente"),
      filename: "existente.jpg",
      content_type: "image/jpeg"
    )
    uploaded_photo = Tempfile.new(["nova-foto", ".jpg"])
    uploaded_photo.write("foto nova")
    uploaded_photo.rewind

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: "Título com foto nova",
        photos: [Rack::Test::UploadedFile.new(uploaded_photo.path, "image/jpeg")]
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload.photos.attachments.size).to eq(2)
    expect(habitation.photos.attachments.map { |attachment| attachment.filename.to_s }).to include("existente.jpg")
  ensure
    uploaded_photo&.close
    uploaded_photo&.unlink
  end

  it "adiciona fotos enviadas por direct upload" do
    habitation = create(:habitation, codigo: "FOTO-DIRECT-#{SecureRandom.hex(6)}", titulo_anuncio: "Título antigo")
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "106",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    direct_upload_io = StringIO.new("foto enviada direto")
    direct_upload_io.rewind
    blob = ActiveStorage::Blob.create_and_upload!(
      io: direct_upload_io,
      filename: "direct-upload.jpg",
      content_type: "image/jpeg",
      metadata: { "tenant_id" => admin.tenant_id }
    )

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: "Título com direct upload",
        photos: [blob.signed_id]
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload.photos.attachments.size).to eq(1)
    expect(habitation.photos.attachments.first.blob).to eq(blob)
  end

  it "enfileira marca d'água das novas fotos fora da requisição" do
    clear_enqueued_jobs
    habitation = create(:habitation, codigo: "FOTO-WATERMARK-#{SecureRandom.hex(6)}", titulo_anuncio: "Título antigo")
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "107",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    setting = PropertySetting.instance
    setting.watermark_image.attach(io: StringIO.new(File.binread(Rails.root.join("spec/fixtures/files/watermark.png"))), filename: "watermark.png", content_type: "image/png")
    direct_upload_io = StringIO.new("foto enviada direto")
    direct_upload_io.rewind
    blob = ActiveStorage::Blob.create_and_upload!(
      io: direct_upload_io,
      filename: "direct-watermark.jpg",
      content_type: "image/jpeg",
      metadata: { "tenant_id" => admin.tenant_id }
    )

    expect do
      patch admin_habitation_path(habitation), params: {
        habitation: {
          titulo_anuncio: "Título com direct upload",
          apply_photo_watermark: "1",
          photos: [blob.signed_id]
        }
      }
    end.to have_enqueued_job(HabitationPhotoWatermarkJob)

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload.photos.attachments.size).to eq(0)
    expect(habitation.watermark_photos.attachments.size).to eq(1)
  end

  it "mantém fotos da API ao adicionar fotos anexadas" do
    api_pictures = [
      { "url" => "https://example.com/api-um.jpg" },
      { "url" => "https://example.com/api-dois.jpg" }
    ]
    habitation = create(
      :habitation,
      codigo: "FOTO-API-KEEP-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Título antigo",
      pictures: api_pictures
    )
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "105",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    uploaded_photo = Tempfile.new(["foto-local", ".jpg"])
    uploaded_photo.write("foto local")
    uploaded_photo.rewind

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: "Título com API preservada",
        photos: [Rack::Test::UploadedFile.new(uploaded_photo.path, "image/jpeg")]
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    habitation.reload
    expect(habitation.pictures).to eq(api_pictures)
    expect(habitation.photos.attachments.size).to eq(1)
  ensure
    uploaded_photo&.close
    uploaded_photo&.unlink
  end

  it "exibe só as fotos anexadas na edição (fonte única: Vista/API fora do manager)" do
    habitation = create(
      :habitation,
      codigo: "FOTO-MIX-#{SecureRandom.hex(6)}",
      pictures: [{ "url" => "https://example.com/api-visivel.jpg" }]
    )
    habitation.photos.attach(
      io: StringIO.new("foto local"),
      filename: "local.jpg",
      content_type: "image/jpeg"
    )

    get modal_admin_habitation_media_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("local.jpg")
    # Vista fora: fotos da API/Vista não são mais renderizadas no manager.
    expect(response.body).not_to include("https://example.com/api-visivel.jpg")
  end

  it "exibe fotos remotas do DWV no organizador sem exigir materialização local" do
    habitation = create(
      :habitation,
      codigo: "MODAL-DWV-#{SecureRandom.hex(6)}",
      imovel_dwv: "Sim",
      pictures: [{ "url" => "https://dwvimagesv1.b-cdn.net/spec/modal-dwv.jpg" }]
    )

    get modal_admin_habitation_media_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("https://dwvimagesv1.b-cdn.net/spec/modal-dwv.jpg")
  end

  it "remove fotos anexadas selecionadas ao salvar o imóvel" do
    habitation = create(:habitation, codigo: "FOTO-DEL-#{SecureRandom.hex(6)}")
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "102",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    habitation.photos.attach(
      io: StringIO.new("foto um"),
      filename: "foto-um.jpg",
      content_type: "image/jpeg"
    )
    habitation.photos.attach(
      io: StringIO.new("foto dois"),
      filename: "foto-dois.jpg",
      content_type: "image/jpeg"
    )
    attachments = habitation.photos.attachments.order(:id).to_a
    habitation.update!(photo_ids_order: attachments.map(&:id))

    perform_enqueued_jobs do
      patch admin_habitation_path(habitation), params: {
        habitation: {
          titulo_anuncio: "Título mantendo uma foto",
          ordered_photo_ids: attachments.map(&:id).join(","),
          remove_photo_ids: attachments.first.id.to_s
        }
      }
    end

    expect(response).to redirect_to(admin_habitations_path)
    habitation.reload
    expect(habitation.photos.attachments.map(&:id)).to contain_exactly(attachments.second.id)
    expect(habitation.photo_ids_order).to eq([attachments.second.id])
    expect(HabitationAuditLog.where(habitation_id: habitation.id, action: "attachments_changed").last.changed_fields).to include("photos_attachments")
  end

  it "remove fotos da API selecionadas ao salvar o imóvel" do
    habitation = create(
      :habitation,
      codigo: "FOTO-API-#{SecureRandom.hex(6)}",
      pictures: [
        { "url" => "https://example.com/um.jpg" },
        { "url" => "https://example.com/dois.jpg" },
        { "url" => "https://example.com/tres.jpg" }
      ]
    )
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "103",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: "Título sem a segunda foto API",
        remove_picture_indices: "1"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload.pictures.map { |picture| picture["url"] }).to eq([
      "https://example.com/um.jpg",
      "https://example.com/tres.jpg"
    ])
  end

  it "salva fotos internas sem removê-las do cadastro" do
    habitation = create(
      :habitation,
      codigo: "FOTO-INTERNA-#{SecureRandom.hex(6)}",
      pictures: [
        { "url" => "https://example.com/api-site.jpg" },
        { "url" => "https://example.com/api-interna.jpg" }
      ]
    )
    habitation.create_address!(
      logradouro: "Rua Fotos",
      numero: "106",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    habitation.photos.attach(
      io: StringIO.new("foto site"),
      filename: "foto-site.jpg",
      content_type: "image/jpeg"
    )
    habitation.photos.attach(
      io: StringIO.new("foto interna"),
      filename: "foto-interna.jpg",
      content_type: "image/jpeg"
    )
    attachments = habitation.photos.attachments.order(:id).to_a

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: "Título com fotos internas",
        site_hidden_photo_ids: attachments.second.id.to_s,
        site_hidden_picture_urls: "https://example.com/api-interna.jpg"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    habitation.reload
    expect(habitation.photos.attachments.map(&:id)).to contain_exactly(*attachments.map(&:id))
    expect(habitation.site_hidden_photo_ids).to contain_exactly(attachments.second.id)
    expect(habitation.pictures.second["site_hidden"]).to eq(true)
    expect(habitation.public_image_sources.map { |source| source["url"] }).not_to include("https://example.com/api-interna.jpg")
    expect(habitation.public_image_sources.filter_map { |source| source["attachment"] }).not_to include(attachments.second)
  end

  it "exibe modal para escolher como concluir o salvamento do cadastro" do
    habitation = create(:habitation, codigo: "SAVE-MODAL-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Como deseja salvar?")
    expect(response.body).to include("Salvar e permanecer")
    expect(response.body).to include("Salvar e sair")
    expect(response.body).to include("Cancelar")
    expect(response.body).to include("data-save-state-target=\"modal\"")
    expect(response.body).to include("data-action=\"save-state#submitStay\"")
    expect(response.body).to include("data-action=\"save-state#submitExit\"")
  end

  it "permanece na ficha de cadastro quando solicitado no salvamento" do
    habitation = create(:habitation, codigo: "SAVE-STAY-#{SecureRandom.hex(6)}", titulo_anuncio: "Título antigo")
    habitation.create_address!(
      logradouro: "Rua Salvamento",
      numero: "123",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    patch admin_habitation_path(habitation), params: {
      save_navigation: "stay",
      habitation: {
        titulo_anuncio: "Título salvo na ficha"
      }
    }

    expect(response).to redirect_to(edit_admin_habitation_path(habitation.id))
    follow_redirect!
    expect(response.body).to include("Imóvel atualizado com sucesso. Você permaneceu na ficha de cadastro.")
    expect(habitation.reload.titulo_anuncio).to eq("Título salvo na ficha")
  end

  it "atualiza o seletor Exibir no site no cadastro do imóvel" do
    habitation = create(:habitation, codigo: "SITE-FLAG-#{SecureRandom.hex(6)}", exibir_no_site_flag: false)
    habitation.create_address!(
      logradouro: "Rua Site Flag",
      numero: "10",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: habitation.titulo_anuncio,
        exibir_no_site_flag: "1"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload.exibir_no_site_flag).to be(true)

    patch admin_habitation_path(habitation), params: {
      habitation: {
        titulo_anuncio: habitation.titulo_anuncio,
        exibir_no_site_flag: "0"
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    expect(habitation.reload.exibir_no_site_flag).to be(false)
  end

  it "oculta classificação de fotos da ficha de pré-cadastro do corretor" do
    broker_profile = default_agent_profile
    broker = create(:admin_user, profile: broker_profile)
    intake = create(
      :habitation,
      :broker_intake,
      admin_user: broker,
      codigo: "FOTO-COR-#{SecureRandom.hex(6)}",
      intake_status: "returned_to_broker"
    )

    sign_in broker
    get edit_admin_habitation_path(intake)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Classificação das Fotos:")
  end

  it "exibe anexos internos para perfil administrativo revisar autorização" do
    manager_profile, administrative_profile = default_administrative_profiles
    administrative_user = create(:admin_user, profile: manager_profile, horizontal_profile: administrative_profile)
    intake = create(:habitation, :broker_intake, admin_user: admin, codigo: "DOC-ADM-#{SecureRandom.hex(6)}", intake_status: "submitted_for_admin_review")
    intake.autorizacoes_venda.attach(
      io: StringIO.new("autorizacao"),
      filename: "autorizacao-administrativo.txt",
      content_type: "text/plain"
    )

    sign_in administrative_user
    get edit_admin_habitation_path(intake)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    documents_pane = page.at_css("#habitationTabsContent > #documents")

    expect(documents_pane).to be_present
    expect(documents_pane["role"]).to eq("tabpanel")
    expect(documents_pane["aria-labelledby"]).to eq("documents-tab")
    expect(response.body).to include("Autorizações de venda")
    expect(response.body).to include("autorizacao-administrativo.txt")
    expect(response.body).to include("Adicionar arquivos")
  end

  it "anexa fichas de cadastro e autorizações pela aba de documentos" do
    habitation = create(:habitation, codigo: "DOC-UP-#{SecureRandom.hex(6)}")
    habitation.create_address!(
      logradouro: "Rua Upload Documento",
      numero: "10",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    ficha = Rack::Test::UploadedFile.new(
      StringIO.new("ficha de cadastro"),
      "text/plain",
      original_filename: "ficha-cadastro.txt"
    )
    autorizacao = Rack::Test::UploadedFile.new(
      StringIO.new("autorizacao de venda"),
      "text/plain",
      original_filename: "autorizacao-venda.txt"
    )

    patch admin_habitation_path(habitation), params: {
      save_navigation: "stay",
      save_anchor: "documents",
      document_upload: "fichas_cadastro",
      habitation: {
        fichas_cadastro: [ficha]
      }
    }

    expect(response).to redirect_to(edit_admin_habitation_path(habitation.id, anchor: "documents"))
    expect(habitation.reload.fichas_cadastro.attachments.map { |attachment| attachment.filename.to_s }).to include("ficha-cadastro.txt")

    patch admin_habitation_path(habitation), params: {
      save_navigation: "stay",
      save_anchor: "documents",
      document_upload: "autorizacoes_venda",
      habitation: {
        autorizacoes_venda: [autorizacao]
      }
    }

    expect(response).to redirect_to(edit_admin_habitation_path(habitation.id, anchor: "documents"))
    expect(habitation.reload.autorizacoes_venda.attachments.map { |attachment| attachment.filename.to_s }).to include("autorizacao-venda.txt")
  end

  it "abre cadastro de proprietário em modal no formulário do imóvel" do
    habitation = create(:habitation, codigo: "PROP-MODAL-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="quickProprietorModal"')
    expect(response.body).to include(quick_create_admin_proprietors_path)
    expect(response.body).to include("Salvar e selecionar")
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('[data-controller="habitation-owner-selector"]')["data-habitation-owner-selector-require-email-value"]).to eq("false")
    expect(page.at_css("#editQuickProprietorForm")).to be_present
    expect(page.at_css('input[name="proprietor[phone_primary]"][data-habitation-owner-selector-target="editPhone"]')).to be_present
    expect(page.at_css('input[name="proprietor[mobile_phone]"][data-habitation-owner-selector-target="editPhone2"]')).to be_present
    expect(page.at_css('input[name="proprietor[mobile_phone]"][data-habitation-owner-selector-target="createPhone2"]')).to be_present
    expect(page.at_css('input[name="proprietor[email]"][data-habitation-owner-selector-target="editEmail"]')).to be_present
    expect(page.at_css('input[name="proprietor[city]"][data-habitation-owner-selector-target="editCity"]')).to be_present
    expect(page.at_css('[data-habitation-owner-selector-target="directAction"]')["hidden"]).to be_nil
    expect(page.at_css('[data-habitation-owner-selector-target="menuAction"]')["hidden"]).not_to be_nil
    expect(response.body).not_to include("<iframe")
    expect(response.body).not_to include(new_admin_proprietor_path(embed: "modal"))
  end

  it "exibe menu para trocar ou remover proprietário quando já existe vínculo" do
    proprietor = create(:proprietor, name: "Proprietário Vinculado")
    habitation = create(:habitation, proprietor:, codigo: "PROP-MENU-#{SecureRandom.hex(6)}")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    menu = page.at_css(".habitation-owner-action-menu")

    expect(menu).to be_present
    expect(menu.text).to include("Trocar proprietário")
    expect(menu.text).to include("Remover proprietário")
    expect(menu.at_css('[data-action*="habitation-owner-selector#remove"]')).to be_present
    expect(page.at_css('[data-habitation-owner-selector-target="directAction"]')).to be_present
    expect(page.at_css('[data-habitation-owner-selector-target="menuAction"]')).to be_present
  end

  it "permite gerente destravado pelo perfil gerenciar proprietário no cadastro do imóvel" do
    locked_fields = Habitations::CadastroFieldRegistry.all_keys - %w[
      proprietor_id
      acao:cadastrar_proprietario
    ]
    manager_profile = Profile.create!(
      tenant: Tenant.default,
      name: "Gerente proprietário liberado #{SecureRandom.hex(6)}",
      axis: Profile::AXES[:vertical],
      position: 708,
      permissions: {
        "admin" => false,
        "imoveis" => {
          "view" => true,
          "edit" => true,
          "scope" => "team",
          "locked_fields" => locked_fields
        }
      }
    )
    manager = create(:admin_user, profile: manager_profile, acting_type: :sales, name: "Gerente proprietário liberado")
    broker = create(:admin_user, profile: default_agent_profile, manager:, acting_type: :sales, name: "Corretor da equipe proprietário")
    proprietor = create(
      :proprietor,
      tenant: Tenant.default,
      name: "Novo Proprietário Selecionado",
      phone_primary: "(47) 99999-1111",
      email: "novo-proprietario@example.com",
      city: "Itajaí"
    )
    habitation = create(
      :habitation,
      tenant: Tenant.default,
      admin_user: broker,
      codigo: "PROP-GER-#{SecureRandom.hex(6)}",
      status: "Venda",
      valor_venda_cents: 900_000_00,
      valor_locacao_cents: 0,
      proprietor_id: nil,
      proprietario: nil
    )

    sign_in manager

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("#quickProprietorModal")).to be_present
    expect(page.at_css('input[type="hidden"][name="habitation[proprietor_id]"]')["disabled"]).to be_nil
    expect(page.at_css('[data-habitation-owner-selector-target="directAction"]')["hidden"]).to be_nil

    patch admin_habitation_path(habitation), params: {
      habitation: {
        proprietor_id: proprietor.id
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    habitation.reload
    expect(habitation.proprietor).to eq(proprietor)
    expect(habitation.proprietario).to eq("Novo Proprietário Selecionado")
    expect(habitation.proprietario_email).to eq("novo-proprietario@example.com")
    expect(habitation.proprietario_cidade).to eq("Itajaí")
  end

  it "remove proprietário vinculado e dados legados ao salvar o imóvel" do
    proprietor = create(:proprietor, name: "Proprietário Antigo")
    habitation = create(
      :habitation,
      proprietor:,
      codigo: "PROP-REMOVE-#{SecureRandom.hex(6)}",
      proprietario: "Proprietário legado",
      proprietario_codigo: "LEG-123",
      proprietario_celular: "(47) 99999-0000",
      proprietario_telefone_comercial: "(47) 3333-0000",
      proprietario_telefone_residencial: "(47) 4444-0000",
      proprietario_email: "legado@example.com",
      proprietario_cidade: "Camboriú"
    )

    patch admin_habitation_path(habitation), params: {
      habitation: {
        proprietor_id: "",
        proprietario: "",
        proprietario_codigo: "",
        proprietario_celular: "",
        proprietario_telefone_comercial: "",
        proprietario_telefone_residencial: "",
        proprietario_email: "",
        proprietario_cidade: ""
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    habitation.reload
    expect(habitation.proprietor_id).to be_nil
    expect(habitation.proprietario).to be_blank
    expect(habitation.proprietario_celular).to be_blank
    expect(habitation.proprietario_email).to be_blank
    expect(habitation.proprietario_cidade).to be_blank
  end

  it "não exibe modal de troca de proprietário para corretor em imóvel publicado" do
    broker_profile = default_agent_profile
    broker = create(:admin_user, profile: broker_profile)
    habitation = create(:habitation, admin_user: broker, codigo: "PROP-COR-#{SecureRandom.hex(6)}", intake_status: "published")

    sign_in broker
    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Proprietário e contatos")
    expect(response.body).not_to include('id="quickProprietorModal"')
    expect(response.body).not_to include(quick_search_admin_proprietors_path)
  end

  it "permite captador visualizar documentos sem anexar ou remover" do
    broker_profile = default_agent_profile
    broker = create(:admin_user, profile: broker_profile)
    habitation = create(:habitation, :broker_intake, admin_user: broker, codigo: "DOC-COR-#{SecureRandom.hex(6)}", intake_status: "returned_to_broker")
    habitation.fichas_cadastro.attach(
      io: StringIO.new("ficha"),
      filename: "ficha.txt",
      content_type: "text/plain"
    )
    attachment = habitation.fichas_cadastro.attachments.first

    sign_in broker
    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("ficha.txt")
    expect(response.body).not_to include("Adicionar arquivos")
    expect(response.body).not_to include(purge_attachment_admin_habitation_path(habitation.id, association: "fichas_cadastro", attachment_id: attachment.id))

    delete purge_attachment_admin_habitation_path(habitation.id, association: "fichas_cadastro", attachment_id: attachment.id)

    expect(response).to redirect_to(edit_admin_habitation_path(habitation.id, anchor: "documents"))
    expect(habitation.reload.fichas_cadastro.attachments.count).to eq(1)
  end

  it "mostra resumo e fotos no detalhe sem expor cadastro interno para corretor não captador" do
    broker_profile = default_agent_profile
    captador = create(:admin_user, profile: broker_profile, name: "Captador Responsável")
    other_broker = create(:admin_user, profile: broker_profile, name: "Outro Corretor")
    habitation = create(
      :habitation,
      admin_user: captador,
      codigo: "SHOW-REST-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Apartamento completo para show",
      proprietario: "Proprietário Sigiloso",
      proprietario_celular: "(47) 99999-9999",
      nome_empreendimento: "Edifício Visível",
      area_privativa_m2: 123,
      tour_virtual: "https://example.com/tour",
      videos: ["https://example.com/video"],
      permuta_localizacao: "Balneário Camboriú",
      tipo_veiculo_aceito_permuta: "SUV",
      intake_origin: Habitation::INTAKE_ORIGIN_BROKER,
      intake_status: "internal",
      vista_referencia_externa: "VISTA-REF-1",
      praia_brava_flag: true,
      home_corporate_flag: true,
      pictures: [{ "url" => "https://imob.sfo3.cdn.digitaloceanspaces.com/spec/foto-api-show.jpg" }]
    )
    habitation.create_address!(
      logradouro: "Rua Show",
      numero: "77",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    habitation.photos.attach(
      io: StringIO.new("foto local show"),
      filename: "foto-local-show.jpg",
      content_type: "image/jpeg"
    )
    habitation.fichas_cadastro.attach(
      io: StringIO.new("documento sigiloso"),
      filename: "ficha-sigilosa.txt",
      content_type: "text/plain"
    )
    habitation.broker_assignments.create!(
      admin_user: captador,
      role: "captador",
      commission_type: "percentage",
      commission_value: 4.5,
      observations: "Vínculo de captação"
    )

    sign_in other_broker
    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Apartamento completo para show")
    expect(response.body).to include("Edifício Visível")
    expect(response.body).not_to include("https://imob.sfo3.cdn.digitaloceanspaces.com/spec/foto-api-show.jpg")
    expect(response.body).to include("foto-local-show.jpg")
    expect(response.body).to include("data-fancybox")
    expect(response.body).to include("Dados principais")
    expect(response.body).to include("Captador")
    expect(response.body).to include("Captador Responsável")
    expect(response.body).to include("Valores")
    expect(response.body).to include("Endereço")
    expect(response.body).to include("Mídia complementar")
    expect(response.body).to include("Balneário Camboriú")
    expect(response.body).to include("https://example.com/tour")
    expect(response.body).to include("https://example.com/video")
    expect(response.body).not_to include("Responsáveis e vínculos")
    expect(response.body).not_to include("Captação e revisão")
    expect(response.body).not_to include("Integrações e códigos externos")
    expect(response.body).not_to include("Publicação, portais e SEO")
    expect(response.body).not_to include("VISTA-REF-1")
    expect(response.body).not_to include("SUV")
    expect(response.body).not_to include("Vínculo de captação")
    expect(response.body).not_to include("Proprietário Sigiloso")
    expect(response.body).not_to include("(47) 99999-9999")
    expect(response.body).not_to include("ficha-sigilosa.txt")
    expect(response.body).not_to include("Anexos e documentos internos")
  end

  it "não mostra Edifício e capacidade quando só existem contadores zerados" do
    habitation = create(
      :habitation,
      codigo: "SHOW-EMPTY-BUILDING-#{SecureRandom.hex(6)}",
      andares_qtd: 0,
      ano_construcao: 0,
      elevadores_qtd: 0,
      aptos_andar: 0,
      aptos_edificio: 0
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Edifício e capacidade")
  end

  it "mostra Edifício e capacidade quando há informação real do edifício" do
    habitation = create(
      :habitation,
      codigo: "SHOW-BUILDING-#{SecureRandom.hex(6)}",
      elevadores_qtd: 2
    )

    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Edifício e capacidade")
    expect(response.body).to include("Elevadores")
  end

  it "mostra nome e telefone do proprietário para o captador do imóvel" do
    broker_profile = default_agent_profile
    captador = create(:admin_user, profile: broker_profile, name: "Captador Show")
    habitation = create(
      :habitation,
      admin_user: captador,
      codigo: "SHOW-CAP-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel do captador",
      proprietario: "Proprietário do Captador",
      proprietario_email: "proprietario@example.com",
      proprietario_celular: "(47) 99999-9999"
    )
    habitation.fichas_cadastro.attach(
      io: StringIO.new("documento"),
      filename: "ficha-captador.txt",
      content_type: "text/plain"
    )

    sign_in captador
    get admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Imóvel do captador")
    expect(response.body).to include("Editar")
    expect(response.body).to include("Proprietário do Captador")
    expect(response.body).to include("55 (47) 99999-9999")
    expect(response.body).to include("https://wa.me/5547999999999")
    expect(response.body).not_to include("proprietario@example.com")
    expect(response.body).not_to include("Anexos e documentos internos")
    expect(response.body).not_to include("ficha-captador.txt")
  end

  it "bloqueia campos sensíveis para corretor ao editar imóvel atribuído" do
    broker_profile = default_agent_profile
    broker = create(:admin_user, profile: broker_profile)
    habitation = create(
      :habitation,
      admin_user: broker,
      codigo: "LOCK-#{SecureRandom.hex(6)}",
      nome_empreendimento: "Empreendimento Original",
      titulo_anuncio: "Título Original",
      descricao_web: "Descrição Original",
      proprietario: "Proprietário Original",
      proprietario_email: "original@example.com",
      valor_venda_cents: 500_000_00
    )
    habitation.create_address!(
      logradouro: "Rua Original",
      numero: "10",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    file = Tempfile.new(["ficha-bloqueada", ".txt"])
    file.write("ficha bloqueada")
    file.rewind

    sign_in broker
    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('input[name="habitation[titulo_anuncio]"]')["readonly"]).to eq("readonly")
    expect(page.at_css('input[name="habitation[nome_empreendimento]"]')["readonly"]).to eq("readonly")
    expect(page.at_css('input[type="hidden"][name="habitation[proprietor_id]"]')["disabled"]).to eq("disabled")
    expect(page.at_css('input[name="habitation[address_attributes][logradouro]"]')["readonly"]).to eq("readonly")
    expect(response.body).not_to include("Adicionar arquivos")

    patch admin_habitation_path(habitation), params: {
      habitation: {
        status: "Aluguel",
        categoria: "Apartamento",
        dormitorios_qtd: "3",
        caracteristicas: ["Mobiliado", "Vista mar"],
        valor_venda_formatted: "600.000,00",
        nome_empreendimento: "Empreendimento Alterado",
        titulo_anuncio: "Título Alterado",
        descricao_web: "Descrição Alterada",
        proprietario: "Proprietário Alterado",
        proprietario_email: "alterado@example.com",
        fichas_cadastro: [Rack::Test::UploadedFile.new(file.path, "text/plain")],
        address_attributes: {
          id: habitation.address.id,
          logradouro: "Rua Alterada",
          numero: "99",
          bairro: "Outro Bairro",
          cidade: "Itajaí",
          uf: "SC"
        }
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    habitation.reload
    expect(habitation).to have_attributes(
      status: "Aluguel",
      categoria: "Casa em Condomínio",
      dormitorios_qtd: 3,
      valor_venda_cents: 600_000_00,
      nome_empreendimento: "Empreendimento Original",
      titulo_anuncio: "Título Original",
      proprietario: "Proprietário Original",
      proprietario_email: "original@example.com"
    )
    expect(habitation.caracteristicas).to include("Mobiliado", "Vista mar")
    expect(habitation.display_description).to include("Descrição Original")
    expect(habitation.display_description).not_to include("Descrição Alterada")
    expect(habitation.address.reload).to have_attributes(
      logradouro: "Rua Original",
      numero: "10",
      bairro: "Centro",
      cidade: "Balneário Camboriú"
    )
    expect(habitation.fichas_cadastro).not_to be_attached
  ensure
    file&.close
    file&.unlink
  end

  it "registra auditoria de alteração do imóvel e exibe o botão de timeline" do
    habitation = create(:habitation, codigo: "AUD-#{SecureRandom.hex(6)}", titulo_anuncio: "Título antigo", exibir_no_site_flag: false)
    habitation.create_address!(
      logradouro: "Rua Auditoria",
      numero: "10",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    expect {
      patch admin_habitation_path(habitation), params: {
        habitation: {
          titulo_anuncio: "Título novo",
          valor_venda_formatted: "950.000,00",
          exibir_no_site_flag: "1"
        }
      }
    }.to change(HabitationAuditLog, :count).by(1)

    expect(response).to redirect_to(admin_habitations_path)
    log = HabitationAuditLog.last
    expect(log).to have_attributes(habitation_id: habitation.id, admin_user_id: admin.id, action: "published")
    expect(log.changed_fields).to include("titulo_anuncio", "valor_venda_cents", "exibir_no_site_flag")

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Central do imóvel")
    expect(response.body).not_to include("Título antigo")

    get operational_hub_admin_habitation_path(habitation, tab: "changes")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Título do anúncio")
    expect(response.body).to include("Título antigo")
    expect(response.body).to include("Título novo")
  end

  it "registra contato com proprietário sem alteração e atualiza o relógio do imóvel" do
    habitation = create(
      :habitation,
      codigo: "OWNER-CONTACT-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Imóvel com contato confirmado",
      data_atualizacao_crm: 10.days.ago
    )
    previous_reference = habitation.data_atualizacao_crm

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Atualizado")
    expect(response.body).to include("Falei com proprietário e não houve alteração")

    expect {
      post confirm_owner_contact_admin_habitation_path(habitation), params: { owner_contact_confirmed: "1" }
    }.to change(HabitationAuditLog, :count).by(1)

    expect(response).to redirect_to(edit_admin_habitation_path(habitation))
    expect(habitation.reload.data_atualizacao_crm).to be > previous_reference

    log = HabitationAuditLog.where(habitation_id: habitation.id).last
    expect(log).to have_attributes(action: "owner_contact_confirmed", admin_user_id: admin.id)
    expect(log.change_summaries).to include(
      hash_including(
        label: "Contato com proprietário",
        after: "Falei com proprietário e não houve alteração"
      )
    )

    get operational_hub_admin_habitation_path(habitation, tab: "changes")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("confirmou contato com o proprietário")
    expect(response.body).to include("Falei com proprietário e não houve alteração")
  end

  it "mostra a fotografia inicial da captação na central do imóvel" do
    habitation = create(
      :habitation,
      :broker_intake,
      admin_user: admin,
      codigo: "CAP-SNAPSHOT-#{SecureRandom.hex(4)}",
      titulo_anuncio: "Título enviado na captação",
      nome_empreendimento: "Edifício Imutável",
      valor_venda_cents: 900_000_00,
      intake_status: "submitted_for_admin_review"
    )
    snapshot = Habitations::BrokerIntakeSnapshot.build(
      habitation,
      actor: admin,
      captured_at: Time.zone.local(2026, 7, 31, 9, 45)
    )
    habitation.update_columns(broker_intake_snapshot: snapshot, titulo_anuncio: "Título alterado pelo administrativo")

    get operational_hub_admin_habitation_path(habitation, tab: "intake")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Fotografia inicial")
    expect(response.body).to include("Dados enviados pelo corretor")
    expect(response.body).to include("Título enviado na captação")
    expect(response.body).to include("Edifício Imutável")
    expect(response.body).not_to include("Título alterado pelo administrativo")
  end

  it "mantém a central do imóvel independente da timeline importada do Vista" do
    habitation = create(:habitation, codigo: "VISTA-TL-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel com timeline Vista")
    HabitationInteraction.create!(
      habitation: habitation,
      admin_user: admin,
      source_table: "VISTA_API_PRONTUARIO",
      source_key: "#{habitation.codigo}:123",
      vista_habitation_code: habitation.codigo,
      subject: "Atualização importada do Vista",
      body: "Descrição alterada no prontuário",
      status: "Concluído",
      occurred_at: Time.zone.parse("2026-06-01 10:30")
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Central do imóvel")
    expect(response.body).to include("Visão geral")
    expect(response.body).to include("Alterações")
    expect(response.body).to include("Publicação")
    expect(response.body).to include("Captação")
    expect(response.body).to include("informações carregadas sob demanda")
    expect(response.body).not_to include("Atualização importada do Vista")
    expect(response.body).not_to include("VISTA_API_PRONTUARIO")
  end

  it "não expõe sincronização com o Vista no CRUD do imóvel" do
    expect(Rails.application.routes.named_routes.names).not_to include(:sync_admin_habitation)
  end

  it "não usa documentos remotos do Vista na edição depois da migração local" do
    habitation = create(:habitation, codigo: "VISTA-DOC-#{SecureRandom.hex(6)}", titulo_anuncio: "Imóvel com documento Vista")
    batch = VistaImportBatch.create!(dump_dir: "spec/vista", status: "completed")
    VistaFileAsset.create!(
      vista_import_batch: batch,
      habitation: habitation,
      table_name: "API_DOCUMENTOS",
      kind: "property_document",
      status: "pending",
      codigo_imovel: habitation.codigo,
      source_path: "documentos/#{habitation.codigo}/autorizacao.pdf",
      source_url: "https://arquivos.example.test/autorizacao.pdf",
      filename: "autorizacao-vista.pdf",
      active_storage_name: "autorizacoes_venda"
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Documentos do Vista")
    expect(response.body).not_to include("autorizacao-vista.pdf")
    expect(response.body).not_to include("https://arquivos.example.test/autorizacao.pdf")
    expect(response.body).to include("Documentos internos")
  end

  it "não exibe bloco de documentos do Vista para imóvel de ficha interna sem integração" do
    habitation = create(
      :habitation,
      :broker_intake,
      codigo: "FICHA-SEM-VISTA-#{SecureRandom.hex(6)}",
      titulo_anuncio: "Ficha concluída internamente",
      intake_status: "internal",
      vista_import_batch_id: nil,
      vista_codigo: nil,
      vista_imo_codigo: nil,
      vista_referencia_externa: nil,
      status_vista: nil
    )

    get edit_admin_habitation_path(habitation)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Documentos do Vista")
    expect(response.body).not_to include("Nenhum documento do Vista vinculado a este imóvel")
  end

  it "registra qualquer campo do cadastro do imóvel, mesmo fora da lista principal" do
    habitation = create(:habitation, codigo: "AUD-FULL-#{SecureRandom.hex(6)}", festival_flag: false, ocupacao_status: "Desocupado")
    habitation.create_address!(
      logradouro: "Rua Auditoria",
      numero: "20",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    patch admin_habitation_path(habitation), params: {
      habitation: {
        festival_flag: "1",
        ocupacao_status: "Ocupado",
        address_attributes: {
          id: habitation.address.id,
          logradouro: "Rua Auditoria Atualizada",
          numero: "20",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC"
        }
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    log = HabitationAuditLog.where(habitation_id: habitation.id).last
    expect(log.changed_fields).to include("festival_flag", "ocupacao_status", "address.logradouro")

    get edit_admin_habitation_path(habitation)

    expect(response.body).to include('name="habitation[festival_flag]"')
    expect(response.body).to include('name="habitation[ocupacao_status]"')
    expect(response.body).to include("Rua Auditoria Atualizada")
  end

  it "registra uploads e remoções de fotos e documentos no histórico" do
    habitation = create(:habitation, codigo: "AUD-DOC-#{SecureRandom.hex(6)}")
    habitation.create_address!(
      logradouro: "Rua Documentos",
      numero: "30",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )
    file = Tempfile.new(["autorizacao", ".txt"])
    file.write("autorizacao")
    file.rewind

    expect {
      patch admin_habitation_path(habitation), params: {
        habitation: {
          autorizacoes_venda: [
            Rack::Test::UploadedFile.new(file.path, "text/plain")
          ]
        }
      }
    }.to change(HabitationAuditLog, :count).by(1)

    expect(response).to redirect_to(admin_habitations_path)
    upload_log = HabitationAuditLog.last
    expect(upload_log).to have_attributes(action: "attachments_changed")
    expect(upload_log.changed_fields).to include("autorizacoes_venda_attachments")

    attachment = habitation.reload.autorizacoes_venda.attachments.first
    return_path = admin_habitations_path(ownership: "all", q: habitation.codigo)
    expect {
      delete "/admin/habitations/#{habitation.id}/purge_attachment/autorizacoes_venda/#{attachment.id}", params: { return_to: return_path }
    }.to change(HabitationAuditLog, :count).by(1)

    expect(response).to redirect_to("#{edit_admin_habitation_path(habitation.id)}?return_to=/admin/habitations&ownership=all&q=#{habitation.codigo}#documents")
    remove_log = HabitationAuditLog.last
    expect(remove_log).to have_attributes(action: "attachments_changed")
    expect(remove_log.changed_fields).to include("autorizacoes_venda_attachments")
    expect(remove_log.change_summaries.first[:before]).to include("autorizacao")
  ensure
    file&.close
    file&.unlink
  end

  it "registra vínculo de corretores e publicação em massa no histórico" do
    broker = create(:admin_user, name: "Corretor Auditor")
    habitation = create(:habitation, codigo: "AUD-BULK-#{SecureRandom.hex(6)}", exibir_no_site_flag: false)
    habitation.create_address!(
      logradouro: "Rua Massa",
      numero: "40",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    patch admin_habitation_path(habitation), params: {
      habitation: {
        broker_assignments_attributes: {
          "0" => {
            admin_user_id: broker.id,
            role: "captador",
            commission_type: "percentage",
            commission_value: "2.5"
          }
        }
      }
    }

    expect(response).to redirect_to(admin_habitations_path)
    broker_log = HabitationAuditLog.where(habitation_id: habitation.id).last
    expect(broker_log).to have_attributes(action: "broker_assignments_changed")
    expect(broker_log.changed_fields).to include("broker_assignments")
    expect(broker_log.change_summaries.first[:after]).to include("Corretor Auditor")

    expect {
      post bulk_publish_admin_habitations_path, params: {
        selected_ids: [habitation.id],
        action_type: "publicar",
        channels: %w[site]
      }
    }.to change(HabitationAuditLog, :count).by(1)

    bulk_log = HabitationAuditLog.last
    expect(bulk_log).to have_attributes(action: "bulk_updated", habitation_id: habitation.id)
    expect(bulk_log.changed_fields).to include("exibir_no_site_flag")
  end

  it "bloqueia cadastro de imóvel com mesma rua, número, prédio e unidade" do
    existing = create(:habitation, codigo: "DUP-#{SecureRandom.hex(6)}", nome_empreendimento: "Edifício Aurora", bloco: "1203")
    existing.create_address!(
      logradouro: "Rua 1500",
      numero: "100",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    expect {
      post admin_habitations_path, params: {
        habitation: {
          categoria: "Apartamento",
          status: "Venda",
          tipo: "Unitário",
          nome_empreendimento: "Edificio Aurora",
          bloco: "Apto 1203",
          address_attributes: {
            logradouro: "Rua 1500",
            numero: "100",
            bairro: "Centro",
            cidade: "Balneário Camboriú",
            uf: "SC"
          }
        }
      }
    }.not_to change(Habitation, :count)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include("Já existe imóvel cadastrado")
  end

  it "permite casa em condomínio no mesmo endereço com complemento diferente" do
    existing = create(:habitation, codigo: "COND-#{SecureRandom.hex(6)}", categoria: "Casa em Condomínio", bloco: "")
    existing.create_address!(
      logradouro: "Rua Higino João Pio",
      numero: "420",
      complemento: "01",
      bairro: "Praia do Estaleirinho",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    expect {
      post admin_habitations_path, params: {
        habitation: {
          categoria: "Casa em Condomínio",
          status: "Venda",
          tipo: "Unitário",
          bloco: "",
          address_attributes: {
            logradouro: "Rua Higino João Pio",
            numero: "420",
            complemento: "02",
            bairro: "Praia do Estaleirinho",
            cidade: "Balneário Camboriú",
            uf: "SC"
          }
        }
      }
    }.to change(Habitation, :count).by(1)

    expect(response).to redirect_to(admin_habitations_path)
  end

  it "retorna duplicidade em tempo real por endereço completo" do
    existing = create(:habitation, codigo: "CHK-#{SecureRandom.hex(6)}", nome_empreendimento: "Edifício Aurora", bloco: "1203")
    existing.create_address!(
      logradouro: "Rua 1500",
      numero: "100",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    get check_admin_habitation_duplicate_path, params: {
      street: "rua 1500",
      number: "100",
      building: "Edificio Aurora",
      unit: "apto 1203",
      status: "Venda"
    }

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)
    expect(payload.fetch("complete")).to eq(true)
    expect(payload.fetch("duplicate")).to eq(true)
    expect(payload.fetch("matches").first.fetch("codigo")).to eq(existing.codigo)
  end

  it "não retorna duplicidade em tempo real quando status comercial é diferente" do
    existing = create(:habitation, codigo: "CHK-STATUS-#{SecureRandom.hex(6)}", status: "Venda", nome_empreendimento: "Edifício Aurora", bloco: "1203")
    existing.create_address!(
      logradouro: "Rua 1500",
      numero: "100",
      bairro: "Centro",
      cidade: "Balneário Camboriú",
      uf: "SC"
    )

    get check_admin_habitation_duplicate_path, params: {
      street: "rua 1500",
      number: "100",
      building: "Edificio Aurora",
      unit: "apto 1203",
      status: "Aluguel"
    }

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)
    expect(payload.fetch("complete")).to eq(true)
    expect(payload.fetch("duplicate")).to eq(false)
    expect(payload.fetch("matches")).to be_empty
  end
  %w[submitted_for_admin_review admin_approved internal returned_to_broker].each do |intake_status|
    it "impede publicação administrativa direta da captação #{intake_status}" do
      intake = create(:habitation, :broker_intake, tenant: admin.tenant, admin_user: admin,
        intake_status: intake_status, titulo_anuncio: "Captação pendente do corretor")
      get edit_admin_habitation_path(intake)
      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)
      expect(document.at_css('input[name="habitation[exibir_no_site_flag]"][type="checkbox"]')["disabled"]).to be_present
      expect(document.css('select[name="habitation[intake_status]"] option').map { |option| option["value"] }).not_to include("published")

      patch admin_habitation_path(intake), params: { habitation: {
        titulo_anuncio: "Captação revisada", exibir_no_site_flag: "1", intake_status: "published"
      } }
      expect(response).to have_http_status(:redirect)
      expect(intake.reload.intake_status).to eq(intake_status)
      expect(intake.exibir_no_site_flag).to be(false)
      expect(intake.broker_released_at).to be_nil
    end
  end

end
