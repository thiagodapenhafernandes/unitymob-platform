require "rails_helper"

RSpec.describe "Admin::SeoSettings", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:admin) { create(:admin_user, :admin, email: "seo-settings-#{SecureRandom.hex(8)}@salute.test") }
  let!(:seo_setting) do
    SeoSetting.create!(
      page_name: "imoveis:seo-settings-list",
      canonical_key: "imoveis:seo-settings-list",
      page_type: "property_listing",
      meta_title: "Buscar imóveis",
      meta_description: "Listagem pública de imóveis",
      canonical_path: "/imoveis",
      access_count: 10,
      seo_score: 88,
      active: true,
      apply_to_public: true,
      robots_index: true,
      ai_insights: "Priorize bairros centrais.\nRevise títulos duplicados."
    )
  end

  before do
    host! "localhost"
    sign_in admin
  end

  it "renderiza o cadastro com o cabeçalho compartilhado" do
    get new_admin_seo_setting_path

    expect(response).to have_http_status(:ok)
    header = Nokogiri::HTML(response.body).at_css(".ax-workspace-heading")
    expect(header.at_css("h1").text.squish).to eq("Novo SEO")
    expect(header.at_css(".ax-workspace-heading__icon .bi-search")).to be_present
    expect(header.at_css("p").text.squish).to eq("Crie uma configuração técnica manual.")
  end

  it "renderiza o inventário SEO com componentes operacionais" do
    SeoSetting.create!(
      page_name: "ai_property_share_collections_show:seo-settings-hidden",
      canonical_key: "ai_property_share_collections_show:seo-settings-hidden",
      page_type: "ai_property_share_collections_show",
      meta_title: "Seleção compartilhada",
      meta_description: "Link privado de compartilhamento",
      canonical_path: "/selecoes/token-seo-settings-hidden",
      access_count: 99,
      seo_score: 91,
      active: true,
      apply_to_public: true,
      robots_index: true
    )

    get admin_seo_settings_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Páginas SEO")
    expect(response.body).to include("ax-workspace-heading")
    expect(response.body).to include("ax-metric-card")
    expect(response.body).to include("Páginas monitoradas")
    expect(response.body).to include("Busca de imóveis")
    expect(response.body).not_to include("Seleção compartilhada")
    expect(response.body).not_to include("/selecoes/token-seo-settings-hidden")
    expect(response.body).to include("Estratégia IA")
    expect(response.body).not_to include("Seo settings")
    expect(response.body).not_to include("seoStrategyModal")
    strategy_link = Nokogiri::HTML(response.body).at_css('a.ax-contextbar__button[href*="ai_integration"]')
    expect(strategy_link).to be_present
    expect(strategy_link["href"]).to include("#ai-integration-content")
    expect(strategy_link.text).to include("Estratégia IA")
    progress_bars = Nokogiri::HTML(response.body).css(".ax-metric-card progress.ax-progress__bar")
    expect(progress_bars).not_to be_empty
    expect(progress_bars).to all(satisfy { |bar| bar["max"] == "100" && bar["style"].nil? })
  end

  it "não permite editar registro antigo de link compartilhado por URL direta" do
    shared_setting = SeoSetting.create!(
      page_name: "ai_property_share_collections_show:seo-settings-direct",
      canonical_key: "ai_property_share_collections_show:seo-settings-direct",
      page_type: "ai_property_share_collections_show",
      meta_title: "Seleção direta",
      meta_description: "Link privado de compartilhamento",
      canonical_path: "/selecoes/token-seo-settings-direct",
      active: true,
      apply_to_public: true,
      robots_index: true
    )

    get edit_admin_seo_setting_path(shared_setting)

    expect(response).to have_http_status(:not_found)
  end

  it "renderiza a edição com painéis operacionais e toggles compartilhados" do
    get edit_admin_seo_setting_path(seo_setting)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Identificação técnica")
    expect(response.body).to include("Snippet para buscadores")
    expect(response.body).to include("Controle público")
    expect(response.body).to include("ax-operational-panel")
    expect(response.body).to include("ax-toggle-chip")
    expect(response.body).to include("data-checked=")
    expect(response.body).to include("ax-sticky-action-footer")
    expect(response.body).not_to include("custom-checkbox-card")
    document = Nokogiri::HTML(response.body)
    insights = document.at_css(".ax-inline-notice__content--multiline")
    expect(insights.text).to include("Priorize bairros centrais", "Revise títulos duplicados")
    expect(insights["style"]).to be_nil
    expect(document.at_css('label.seo-editor-field-head[for="seo_setting_meta_title"] [data-seo-count="title"]')).to be_present
    expect(document.at_css('textarea[name="seo_setting[meta_description]"][data-seo-field="description"]')).to be_present
    expect(document.at_css('input[type="file"][name="seo_setting[og_image_file]"]')).to be_present
  end

  it "atualiza metadados e flags pelo formulário compartilhado" do
    get edit_admin_seo_setting_path(seo_setting)
    csrf = Nokogiri::HTML(response.body).at_css('meta[name="csrf-token"]')&.[]("content")

    patch admin_seo_setting_path(seo_setting), params: {
      seo_setting: {
        meta_title: "Título SEO atualizado",
        meta_description: "Descrição SEO atualizada",
        focus_keyword_list: "imóveis, centro",
        robots_index: "1",
        robots_follow: "0"
      }
    }, headers: { "X-CSRF-Token" => csrf }

    expect(response).to redirect_to(edit_admin_seo_setting_path(seo_setting))
    seo_setting.reload
    expect(seo_setting).to have_attributes(
      meta_title: "Título SEO atualizado",
      meta_description: "Descrição SEO atualizada",
      robots_index: true,
      robots_follow: false
    )
    expect(seo_setting.focus_keywords.pluck(:keyword)).to contain_exactly("imóveis", "centro")
  end
  it "localiza uma busca pela URL com UTMs e por termos dos filtros" do
    seo_setting.update!(canonical_key: Seo::PageIdentity.property_listing_key(category: ["Apartamento", "Cobertura"], transaction_type: "aluguel"),
      canonical_path: "/imoveis?category%5B%5D=Apartamento&category%5B%5D=Cobertura&transaction_type=aluguel",
      normalized_params: { category: ["Apartamento", "Cobertura"], transaction_type: "aluguel" },
      last_generated_from_path: "/imoveis/aluguel/apartamento+cobertura?utm_source=google")
    get admin_seo_settings_path, params: { q: "https://site.example/imoveis/aluguel/apartamento+cobertura?utm_source=google&utm_campaign=aluguel" }
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css("table").text).to include("Buscar imóveis")
    get admin_seo_settings_path, params: { q: "Apartamento", page_type: "property_listing" }
    expect(Nokogiri::HTML(response.body).at_css("table").text).to include("Buscar imóveis")
    get admin_seo_settings_path, params: { q: "https://site.example/imoveis?utm_source=google&transaction_type=aluguel&category%5B%5D=Apartamento&category%5B%5D=Cobertura" }
    expect(Nokogiri::HTML(response.body).at_css("table").text).to include("Buscar imóveis")
  end

  it "não expõe páginas de outra conta nos filtros e trata curingas como texto" do
    other = Tenant.create!(name: "Outro site", slug: "seo-other-#{SecureRandom.hex(4)}")
    other.seo_settings.create!(page_name: "other", canonical_key: "other", meta_title: "Segredo da outra conta", page_type: "property_listing", canonical_path: "/imoveis")
    get admin_seo_settings_path, params: { q: "Segredo" }
    expect(Nokogiri::HTML(response.body).at_css("table").text).not_to include("Segredo da outra conta")
    get admin_seo_settings_path, params: { q: "%" }
    expect(Nokogiri::HTML(response.body).at_css("table").text).not_to include("Buscar imóveis")
    expect(response.body).to include("Nenhuma página encontrada", "Revise o texto ou o tipo selecionado.")
  end

  it "aceita links com parâmetros malformados sem interromper o inventário" do
    get admin_seo_settings_path, params: { q: "https://site.example/imoveis?city[]=Centro&city[bairro]=Praia" }
    expect(response).to have_http_status(:ok)
  end

end
