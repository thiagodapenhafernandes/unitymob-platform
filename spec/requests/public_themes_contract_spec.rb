require "rails_helper"

# Contrato de todos os temas do site público (docs/public-theme-contract.md).
# Percorre Tenant::PUBLIC_SITE_THEMES — que lista as folhas de
# public_site_themes/ —, então um tema criado depois entra aqui sozinho e
# precisa emitir os mesmos componentes que os atuais. Falhou num tema só?
# O componente foi feito para um tema e esqueceu os outros.
RSpec.describe "Contrato dos temas públicos", type: :request do
  let(:tenant) { Tenant.default }
  let(:address) { { logradouro: "Av. Brasil", numero: "1", bairro: "Centro", cidade: "Itajaí", uf: "SC" } }

  before do
    host! "localhost"
    Tenants::LocalPublicHostOverride.clear!
    Rails.cache.clear
    HomeSetting.instance(tenant:).update!(search_filter_display_mode: "floating", mobile_search_filter_display_mode: "floating")
  end

  after { Tenants::LocalPublicHostOverride.clear! }

  def html = Nokogiri::HTML(response.body)

  Tenant::PUBLIC_SITE_THEMES.each do |theme_key, theme|
    variant = theme[:variant].presence || "default"

    context "tema #{theme_key} (variante #{variant})" do
      before { tenant.update_columns(public_site_theme: theme_key) }

      it "exibe Shorts na home e no detalhe e vídeos no empreendimento usando o mesmo player" do
        short_url = "https://www.youtube.com/shorts/_2SaTVBZn0o"
        property = create(:habitation, tenant:, short_video_url: short_url, address_attributes: address)
        hidden = create(:habitation, tenant:, short_video_url: short_url, exibir_no_site_flag: false, address_attributes: address)
        section = tenant.home_sections.create!(section_type: :featured_videos, title: "Vídeos", active: true, order_position: 1)
        section.home_section_items.create!(source_type: "external", title: "Manual preservado", source_url: "https://youtu.be/dQw4w9WgXcQ", active: true)
        get root_path
        expect(response).to have_http_status(:ok)
        triggers = html.css(".home-video-card__trigger")
        expect(triggers.map { |node| node["data-property-url"] }).to include(habitation_path(property))
        expect(triggers.map { |node| node["data-property-url"] }).not_to include(habitation_path(hidden))
        expect(triggers.map { |node| node["data-title"] }).to include("Manual preservado")
        expect(html.at_css("[data-home-video-showcase-target='railNext']")).to be_present
        expect(html.at_css("[data-home-video-showcase-target='propertyLink']")["data-turbo-frame"]).to eq("_top")
        get habitation_path(property)
        expect(response).to have_http_status(:ok)
        expect(html.at_css(".public-theme-property-videos--#{variant} iframe")["src"]).to include("/embed/_2SaTVBZn0o?autoplay=0")
        development = create(:habitation, tenant:, tipo: "Empreendimento", nome_empreendimento: "Vídeos", short_video_url: short_url, videos: ["https://youtu.be/dQw4w9WgXcQ"], address_attributes: address)
        get empreendimento_details_path(development)
        expect(response).to have_http_status(:ok)
        expect(html.css(".public-theme-property-videos--#{variant} iframe").size).to eq(2)
      end

      it "usa a captura compartilhada no contato administrativo e nos formulários publicados" do
        form = PublicForm.ensure_default_announce_property!(tenant: tenant)
        get "/contato"
        expect(response).to have_http_status(:ok)
        contact = html.at_css("form[action='#{contacts_path}']")
        expect(contact["data-controller"]).to include("form-attribution")
        expect(contact["data-action"]).to include("formdata->form-attribution#append")
        public_form = html.at_css("form[action='#{public_form_submissions_path(form.slug)}']")
        expect(public_form["data-controller"]).to include("form-attribution")
        expect(public_form["data-action"]).to include("formdata->form-attribution#append", "submit->public-form-modal#submit")
      end

      it "compartilha o contexto estruturado de rastreamento sem depender do tema" do
        Setting.set('tracking.structured_events_enabled','true',tenant:tenant)
        TrackingIntegrationSetting.clear_cache(tenant:tenant)
        property=create(:habitation,tenant:tenant,exibir_no_site_flag:true,address_attributes:address)
        get habitation_path(property)
        expect(response).to have_http_status(:ok)
        context=JSON.parse(html.at_css('#unitymob-tracking-context').text)
        expect(context).to include('page_type'=>'property','business_type'=>'venda','property_id'=>property.id.to_s)
        expect(context.dig('ecommerce','items',0,'item_id')).to eq(property.codigo)
      end

      it "usa o título Corporate configurado pela conta" do
        HomeSetting.instance(tenant: tenant).update!(corporate_title: "Salute Corporate")
        create(:habitation, tenant: tenant, status: "Aluguel", valor_locacao_cents: 100_000,
          home_corporate_flag: true, exibir_no_site_flag: true, address_attributes: address)
        tenant.home_sections.create!(section_type: :rentals, title: "Locação", active: true, order_position: 1)
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Salute Corporate")
        expect(response.body).not_to include("Private Corporate")
      end

      it "separa aluguel anual de diária na busca compartilhada" do
        monthly = create(:habitation, tenant:, status: "Aluguel", intake_modalidade: nil,
          valor_locacao_cents: 300_000, exibir_no_site_flag: true, address_attributes: address)
        daily = create(:habitation, tenant:, status: "Diária", intake_modalidade: nil,
          valor_locacao_cents: 30_000, exibir_no_site_flag: true, address_attributes: address)
        daily_modality = create(:habitation, tenant:, status: "Aluguel", intake_modalidade: "locacao_diaria",
          valor_locacao_cents: 40_000, exibir_no_site_flag: true, address_attributes: address)

        get "/imoveis/aluguel"
        expect(response).to have_http_status(:ok)
        ids = html.css("[data-property-id]").map { |node| node["data-property-id"] }
        expect(ids).to include(monthly.id.to_s)
        expect(ids).not_to include(daily.id.to_s, daily_modality.id.to_s)

        get "/imoveis/diaria"
        expect(response).to have_http_status(:ok)
        ids = html.css("[data-property-id]").map { |node| node["data-property-id"] }
        expect(ids).to include(daily.id.to_s, daily_modality.id.to_s)
        expect(ids).not_to include(monthly.id.to_s)
      end

      it "publica diária na busca e no detalhe com preço por dia e sem total mensal" do
        property = create(:habitation, tenant: tenant, codigo: "9780-DIARIA", status: "Diária",
          titulo_anuncio: "Apartamento de temporada", valor_locacao_cents: 300_000, valor_venda_cents: 0,
          valor_condominio_cents: 50_000, exibir_no_site_flag: true, address_attributes: address)
        get habitations_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("/dia", "9780-DIARIA")
        get habitation_path(property)
        expect(response).to have_http_status(:ok)
        price_card = html.at_css(".public-habitations-show__price-card")
        expect(price_card.text).to include("/dia", "3.000")
        expect(price_card.text).not_to include("/mês", "Total mensal", "Taxas inclusas")
        property.update!(status: "Suspenso", motivo_suspensao: "Fora de pauta")
        get habitation_path(property)
        expect(response).to redirect_to(habitations_path)
      end

      it "mantém identificação e preço do imóvel antes das promoções" do
        property = create(:habitation, tenant:, exibir_no_site_flag: true,
          valor_venda_cents: 189_000_000, address_attributes: address)
        tenant.banners.create!(title: "Outras oportunidades", positions: ["property_detail"], active: true)

        get habitation_path(property)

        expect(response).to have_http_status(:ok)
        expect(html.at_css("h1").text).to include(property.display_title)
        expect(html.css(".public-habitations-show__price-card").text).to include("1.890.000")
        promotion = html.at_css(".public-habitations-show__promotion")
        if variant == "default"
          expect(promotion.text).to include("Outras oportunidades")
          expect(response.body.index("<h1")).to be < response.body.index('class="public-habitations-show__promotion')
        else
          expect(promotion).to be_nil
        end
      end

      it "reabre o detalhe pelo cache HTTP sem renderizar novamente uma resposta 304" do
        property = create(:habitation, tenant:, exibir_no_site_flag: true, address_attributes: address)
        get habitation_path(property)
        expect(response).to have_http_status(:ok)
        etag = response.headers.fetch("ETag")

        get habitation_path(property), headers: { "If-None-Match" => etag }

        expect(response).to have_http_status(:not_modified)
        expect(response.body).to be_empty
      end

      it "mantém os assets de reload estáveis entre home, busca e detalhe" do
        property = create(:habitation, tenant:, exibir_no_site_flag: true, address_attributes: address)
        tracked_assets = [root_path, habitations_path, habitation_path(property)].map do |path|
          get path
          expect(response).to have_http_status(:ok)
          links = html.css('head link[data-turbo-track="reload"]')
          expect(links).to all(satisfy { |link| link["rel"] == "stylesheet" && link["onload"].nil? })
          links.map(&:to_html).sort
        end
        expect(tracked_assets.uniq.size).to eq(1)
      end

      it "home: folha do tema, menu, filtro global e seções com o cabeçalho do contrato" do
        create_list(:habitation, 2, tenant:, exibir_no_site_flag: true, address_attributes: address)
        section = tenant.home_sections.create!(section_type: :featured_properties, title: "Destaques", active: true,
                                               order_position: 1, property_filters: { "exibir_no_site" => "1" })

        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("public_site_themes/#{theme_key}")
        expect(html.at_css(".public-theme-navigation-overlay--#{variant}[data-controller='navigation-overlay']")).to be_present
        expect(html.at_css(".public-theme-filter-drawer--#{variant}")).to be_present
        expect(response.body.index('type="importmap"')).to be < response.body.index('rel="modulepreload" href="/assets/controllers/')
        expect(html.css("link[rel=modulepreload]").map { |link| link["href"] }.join).to include("category_filter_controller")
        deferred_filter = html.at_css("#filtroForm > template[data-filter-drawer-target=content]")
        expect(deferred_filter).to be_present
        expect(deferred_filter.at_css("button[type=submit]")).to be_present
        expect(html.at_css(".public-theme-filter-fab--#{variant}")).to be_present
        block = html.at_css("[data-public-home-section='#{section.id}']")
        expect(block.at_css(".public-theme-section__head--#{variant} .public-theme-section__title").text.strip).to eq("Destaques")
        expect(block.at_css(".public-theme-section__cta--#{variant}")).to be_present
        expect(block.css("[data-property-id]")).to be_present
      end

      it "home: links dos cards escapam do turbo-frame (navegação de página cheia)" do
        create_list(:habitation, 2, tenant:, exibir_no_site_flag: true, address_attributes: address)
        tenant.home_sections.create!(section_type: :featured_properties, title: "Destaques", active: true,
                                    order_position: 1, property_filters: { "exibir_no_site" => "1" })

        get root_path

        expect(response).to have_http_status(:ok)
        card_links = html.css("[data-property-id] a[href]")
        expect(card_links).to be_present
        card_links.each do |link|
          expect(link["data-turbo-frame"]).to eq("_top")
          expect(link["data-turbo"]).to eq("false")
        end
      end

      it "página do imóvel: bloco do empreendimento, bairro, cidades e mapa na variante" do
        development = create(:habitation, codigo: "DEV-#{theme_key}", tipo: "Empreendimento", categoria: "Apartamento",
                                          nome_empreendimento: "Residencial Contrato", address_attributes: address)
        unit = create(:habitation, slug: "unidade-#{theme_key.dasherize}", categoria: "Apartamento",
                                   codigo_empreendimento: development.codigo, address_attributes: address)
        create(:habitation, slug: "vizinho-#{theme_key.dasherize}", address_attributes: address)

        get habitation_path(unit)

        expect(response).to have_http_status(:ok)
        expect(html.at_css(".public-theme-property-development--#{variant}")).to be_present
        expect(html.at_css(".public-theme-city-links--#{variant}")).to be_present
        expect(html.at_css(".public-theme-property-map--#{variant}")).to be_present
        expect(html.at_css(".public-theme-navigation-overlay--#{variant}")).to be_present
      end

      it "simulador de financiamento: página e bloco do imóvel à venda na variante" do
        sale = create(:habitation, tenant:, exibir_no_site_flag: true, status: "Venda", valor_venda_cents: 700_000_00,
                                   slug: "venda-#{theme_key.dasherize}", address_attributes: address)

        get simulador_path
        expect(response).to have_http_status(:ok)
        expect(html.at_css(".public-theme-page-head--#{variant}")).to be_present
        expect(html.at_css(".public-theme-financing-simulator--#{variant}[data-controller='financing-simulator']")).to be_present

        get habitation_path(sale)
        expect(html.at_css(".public-theme-financing-trigger--#{variant}")).to be_present
        expect(html.at_css(".public-theme-financing-modal--#{variant} .public-theme-financing-simulator--#{variant}.public-theme-financing-simulator--property")).to be_present
      end

      it "empreendimentos: cabeçalho de página, card compartilhado e paginação do tema" do
        development = create(:habitation, tipo: "Empreendimento", nome_empreendimento: "Torre Contrato", address_attributes: address)
        create(:habitation, codigo_empreendimento: development.codigo, address_attributes: address)

        get empreendimentos_path

        expect(response).to have_http_status(:ok)
        expect(html.at_css(".public-theme-developments--#{variant} .public-theme-page-head--#{variant}")).to be_present
        expect(html.at_css(".public-theme-dev-card")).to be_present
        expect(html.at_css(".public-theme-navigation-overlay--#{variant}")).to be_present
      end

      it "empreendimento: canonical limpo, oferta real e FAQ visível igual ao schema" do
        development = create(:habitation, tenant: tenant, tipo: "Empreendimento", nome_empreendimento: "Residencial Contrato", slug: "legado-#{theme_key.dasherize}", address_attributes: address)
        create(:habitation, tenant: tenant, codigo_empreendimento: development.codigo, suites_qtd: 1, vagas_qtd: 1, address_attributes: address)
        get empreendimento_details_path(development), params: { class: "absolute", data: { action: "click" }, utm_source: "google" }

        expect(response).to have_http_status(:ok)
        expect(html.css("h1").size).to eq(1)
        expect(html.at_css("title").text).to include("Residencial Contrato em Centro, Itajaí", "imóveis à venda")
        expect(html.at_css('link[rel="canonical"]')["href"]).to eq("http://localhost/empreendimento/#{development.slug}")
        units = html.at_css("#unidades.public-theme-development-units--#{variant}")
        expect(units).to be_present
        expect(html.at_css('.public-theme-development-units__link[href="#unidades"]')).to be_present
        expect(html.css(".public-development-show__contact-card, .public-theme-development-contact")).to be_empty
        expect(html.css("[data-action*='lead-capture#open'][data-property-id='#{development.id}']")).to be_empty
        expect(units.css("[data-action*='lead-capture#open']")).not_to be_empty
        faq = html.at_css(".public-theme-development-faq--#{variant}")
        expect(faq).to be_present
        expect(faq.text).to include("1 suíte", "1 vaga")
        schema = html.css('script[type="application/ld+json"]').flat_map { |node| JSON.parse(node.text).fetch("@graph", []) }.find { |item| item["@type"] == "FAQPage" }
        schema.fetch("mainEntity").each do |item|
          expect(faq.text).to include(item["name"], item.dig("acceptedAnswer", "text"))
        end
      end

      it "empreendimento sem unidades permanece informativo e sem contato proprio" do
        development = create(:habitation, tenant: tenant, tipo: "Empreendimento", nome_empreendimento: "Sem unidades", address_attributes: address)
        get empreendimento_details_path(development)

        expect(response).to have_http_status(:ok)
        expect(html.at_css("#unidades").text).to include("Nenhuma unidade disponível no momento.")
        expect(html.css(".public-theme-development-units__link, .public-development-show__contact-card, .public-theme-development-contact")).to be_empty
        expect(html.css("[data-action*='lead-capture#open'][data-property-id='#{development.id}']")).to be_empty
      end

      it "página por blocos: vídeo, iframe, imagem e colunas na variante" do
        page = tenant.landing_pages.create!(title: "Mídia #{theme_key}", slug: "midia-#{theme_key.dasherize}", status: "published", layout_columns: 2)
        page.blocks.create!(block_type: "text", position: 1, data: { "heading" => "Esquerda", "span" => "1" })
        page.blocks.create!(block_type: "video", position: 2, data: { "url" => "https://youtu.be/dQw4w9WgXcQ", "span" => "1" })
        page.blocks.create!(block_type: "embed", position: 3, data: { "url" => "https://example.com/mapa" })
        image = page.blocks.create!(block_type: "image", position: 4, data: { "alt" => "Foto" })
        image.image_desktop.attach(io: StringIO.new(File.binread(Rails.root.join("public/icon.png"))), filename: "f.png", content_type: "image/png")

        get public_landing_page_path(page.slug)

        expect(response).to have_http_status(:ok)
        expect(html.at_css(".public-landing-page__row.has-cols-2 .public-theme-block-video--#{variant} iframe[src*='youtube-nocookie.com/embed/dQw4w9WgXcQ']")).to be_present
        expect(html.at_css(".public-theme-block-embed--#{variant} iframe[sandbox][src='https://example.com/mapa']")).to be_present
        expect(html.at_css(".public-theme-block-image--#{variant} img[alt='Foto']")).to be_present
      end

      it "página por blocos: capa, texto, vitrine e botão na variante, com um único H1" do
        create(:habitation, tenant:, slug: "bloco-#{theme_key.dasherize}", categoria: "Apartamento", exibir_no_site_flag: true, address_attributes: address)
        page = tenant.landing_pages.create!(title: "Página #{theme_key}", slug: "pagina-#{theme_key.dasherize}", status: "published")
        page.blocks.create!(block_type: "cover", position: 1, data: { "subtitle" => "Subtítulo", "button_label" => "Fale", "button_url" => "#modal-fale" })
        page.blocks.create!(block_type: "text", position: 2, data: { "heading" => "Sobre", "body" => "<p>Texto <strong>forte</strong></p>" })
        page.blocks.create!(block_type: "property_showcase", position: 3, data: { "heading" => "Vitrine", "visitor_filters" => false })
        page.blocks.create!(block_type: "button", position: 4, data: { "label" => "Quero", "url" => "/contato" })

        get public_landing_page_path(page.slug)

        expect(response).to have_http_status(:ok)
        expect(html.css("h1").size).to eq(1)
        expect(html.at_css(".public-theme-block-cover--#{variant} h1.public-theme-block-cover__title")).to be_present
        expect(html.at_css(".public-theme-block-text--#{variant} .public-theme-block-text__body strong").text).to eq("forte")
        expect(html.at_css(".public-theme-block-showcase--#{variant} [data-property-id]")).to be_present
        expect(html.at_css(".public-theme-block-button--#{variant} a[href='/contato']").text).to eq("Quero")
      end
    end
  end

  it "o CSS da variante padrão fica escopado (carrega junto de todos os temas)" do
    # application.css entra em todas as páginas; regra sem --default vazaria
    # para o luxury. Só a transição comum do menu é compartilhada de propósito.
    %w[_public_theme_navigation_overlay _public_global_search_drawer _public_theme_listing _public_theme_home _public_theme_financing_simulator].each do |file|
      css = Rails.root.join("app/assets/stylesheets/components/#{file}.scss").read
      component_rules = css.scan(/^\.public-theme-(?:filter-drawer|filter-fab|page-head|developments|home-section|section__head|section__cta|navigation-overlay--|financing-(?:simulator|trigger|page))[\w-]*[^{]*\{/)
      expect(component_rules.reject { _1.include?("--default") }).to be_empty, "#{file}: #{component_rules.reject { _1.include?('--default') }.first}"
    end
  end

  it "o menu em tela cheia fica acima de qualquer header personalizado no admin" do
    # CSS do header é livre por conta (a Conexão usa z-index: 997); o menu
    # precisa ficar acima dele e do botão do filtro global em todos os temas.
    sources = {
      "default" => Rails.root.join("app/assets/stylesheets/components/_public_theme_navigation_overlay.scss").read,
      "salute-luxury" => Rails.root.join("app/assets/stylesheets/public_site_themes/salute_luxury.css").read
    }
    sources.each do |variant, css|
      z = css[/\.public-theme-navigation-overlay(?:--default)? \{[^}]*?z-index: (\d+)/m, 1].to_i
      expect(z).to be > 2_147_481_000, "menu da variante #{variant} com z-index #{z}"
    end
  end
end

