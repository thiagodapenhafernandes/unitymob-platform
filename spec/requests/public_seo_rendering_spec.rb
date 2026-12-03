require "rails_helper"

RSpec.describe "Public SEO rendering", type: :request do
  ["0", "1"].each do |inventory_enabled|
    it "keeps home canonical clean with inventory #{inventory_enabled}, including legacy records" do
      tenant = Tenant.default
      tenant.tenant_domains.create!(hostname: "canonical.example.test", primary_domain: true)
      Setting.set(Seo::PageTracker::AUTO_INVENTORY_SETTING, inventory_enabled, tenant: tenant)
      seo = tenant.seo_settings.create!(page_name: "home", canonical_key: "home", canonical_path: "/", active: true, apply_to_public: true, manual_mode: true, meta_title: "Título aprovado")
      seo.update_columns(canonical_path: "/?class=absolute&data%5Bcontroller%5D=marketing-tracker&v=old")
      host! "localhost"

      get "/", params: { class: "absolute", data: { action: "click->marketing-tracker#track" }, v: "old", utm_source: "google" }

      expect(response).to have_http_status(:ok)
      html = Nokogiri::HTML(response.body)
      expect(html.at_css('link[rel="canonical"]')["href"]).to eq("https://canonical.example.test/")
      expect(html.at_css('meta[property="og:url"]')["content"]).to eq("https://canonical.example.test/")
      expect(html.at_css("title").text).to eq("Título aprovado")
      expect(seo.reload.meta_title).to eq("Título aprovado")
    end
  end

  it "cleans canonical even without an SEO record or automatic discovery" do
    host! "localhost"
    Setting.set(Seo::PageTracker::AUTO_INVENTORY_SETTING, "0", tenant: Tenant.default)
    get "/", params: { class: "absolute", data: { controller: "marketing-tracker" }, v: "2", utm_source: "google" }
    expect(Nokogiri::HTML(response.body).at_css('link[rel="canonical"]')["href"]).to eq("http://localhost/")
  end

  it "uses the selected locations in the heading and preserves both in the canonical" do
    host! "localhost"
    create(:habitation, tenant: Tenant.default)
    Setting.set(Seo::PageTracker::AUTO_INVENTORY_SETTING, "0", tenant: Tenant.default)
    Tenant.default.seo_settings.create!(page_name: "imoveis", canonical_key: "imoveis", canonical_path: "/imoveis", meta_title: "Busca genérica", active: true, apply_to_public: true)
    get "/imoveis", params: { city: ["Balneário Camboriú", "Itajaí"], transaction_type: "venda" }
    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    expect(html.at_css("h1").text).to include("à venda", "Balneário Camboriú", "Itajaí")
    expect(html.at_css("title").text).not_to eq("Busca genérica")
    canonical = html.at_css('link[rel="canonical"]')["href"]
    expect(Rack::Utils.parse_nested_query(URI.parse(canonical).query)["city"]).to match_array(["Balneário Camboriú", "Itajaí"])
  end

  it "does not index empty searches when automatic discovery is disabled" do
    host! "localhost"
    Setting.set(Seo::PageTracker::AUTO_INVENTORY_SETTING, "0", tenant: Tenant.default)
    Tenant.default.seo_settings.create!(page_name: "imoveis", canonical_key: "imoveis", canonical_path: "/imoveis", active: true, apply_to_public: true, robots_index: true)
    get "/imoveis", params: { city: ["Cidade sem imóveis"] }
    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('meta[name="robots"]')["content"]).to include("noindex")
    expect(Rack::Utils.parse_nested_query(URI(html.at_css('link[rel="canonical"]')["href"]).query)["city"]).to eq("Cidade sem imóveis")
  end

  it "renders active account SEO and Open Graph metadata on home and listing" do
    tenant = Tenant.default
    %w[home imoveis].each do |page|
      tenant.seo_settings.create!(
        page_name: page, canonical_key: page, page_type: page == "home" ? "home_index" : "property_listing",
        canonical_path: page == "home" ? "/" : "/imoveis", canonical_url: "http://localhost/#{page == 'home' ? '' : page}",
        meta_title: "#{page} da conta", og_title: "#{page} compartilhado",
        active: true, apply_to_public: true, robots_index: true
      )
    end
    host! "localhost"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css('link[rel="describedby"]')["href"]).to eq("/llms.txt")
    expect(response.body).to include("<title>home da conta</title>", 'content="home compartilhado"')
    create(:habitation, tenant: tenant)
    get "/imoveis"
    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    schema = html.css('script[type="application/ld+json"]').map { |node| JSON.parse(node.text) }.find { |data| data["@type"] == "ItemList" }
    expect(schema.fetch("name")).to eq(html.at_css("title").text)
  end
  it "keeps search metadata stable when a result has a discount, unless explicitly filtered" do
    host! "localhost"
    property = create(:habitation, tenant: Tenant.default, valor_venda_cents: 100_000_000, valor_venda_anterior_cents: 120_000_000)
    filters = { city: ["Balneário Camboriú"], transaction_type: "venda" }
    get "/imoveis", params: filters
    html = Nokogiri::HTML(response.body)
    title = html.at_css("title").text
    expect(title).to include("à Venda", "Balneário Camboriú")
    expect(title).not_to match(/Preço Baixo|Desconto|Luxo|Exclusividade|Valor Reduzido/)
    expect(html.at_css('meta[name="description"]')["content"]).not_to include("valor reduzido")
    property.update!(valor_venda_anterior_cents: nil)
    get "/imoveis", params: filters.merge(utm_campaign: "outra-campanha")
    expect(Nokogiri::HTML(response.body).at_css("title").text).to eq(title)
    get "/imoveis", params: filters.merge(characteristics: ["opportunity"])
    opportunity_html = Nokogiri::HTML(response.body)
    expect(opportunity_html.at_css("title").text).to include("Valor Reduzido")
    expect(opportunity_html.at_css('meta[name="description"]')["content"]).to include("Opções com valor reduzido.")
    expect(opportunity_html.at_css('meta[name="description"]')["content"]).not_to include("com com")
  end

  it "applies the exact search manual title across UTMs and preserves it on discovery" do
    host! "localhost"
    create(:habitation, tenant: Tenant.default)
    filters = { city: ["Balneário Camboriú"], transaction_type: "venda" }
    get "/imoveis", params: filters
    seo = Tenant.default.seo_settings.find_by!(page_type: "property_listing")
    seo.update!(meta_title: "Seleção aprovada para campanha", manual_mode: true, active: true, apply_to_public: true)
    get "/imoveis", params: filters.merge(utm_source: "google", utm_campaign: "campanha")
    html = Nokogiri::HTML(response.body)
    expect(html.at_css("title").text).to eq("Seleção aprovada para campanha")
    expect(html.at_css("h1").text).to include("à venda", "Balneário Camboriú")
    expect(seo.reload.meta_title).to eq("Seleção aprovada para campanha")
  end

  it "refreshes old discovered search metadata without overwriting manually approved or AI generated copy" do
    host! "localhost"
    create(:habitation, tenant: Tenant.default)
    get "/imoveis", params: { transaction_type: "venda" }
    seo = Tenant.default.seo_settings.find_by!(page_type: "property_listing")
    seo.update!(meta_title: "Preço Baixo: antigo", manual_mode: false, auto_discovered: true)
    get "/imoveis", params: { transaction_type: "venda", utm_source: "google" }
    expect(seo.reload.meta_title).not_to include("Preço Baixo")
    seo.update!(meta_title: "Texto da IA", ai_generated_at: Time.current)
    get "/imoveis", params: { transaction_type: "venda", utm_source: "meta" }
    expect(seo.reload.meta_title).to eq("Texto da IA")
  end

end
