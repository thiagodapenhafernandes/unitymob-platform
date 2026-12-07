require "rails_helper"

RSpec.describe "Habitation details", type: :request do
  include Devise::Test::IntegrationHelpers

  before do
    host! "localhost"
    allow_any_instance_of(HabitationsController).to receive(:social_image_url_accessible?).and_return(true)
  end

  def public_photo_url(filename)
    "#{Storage::PublicPropertyPhoto.public_base_url}/spec/#{filename}"
  end

  def csrf_token_from(path)
    get path
    csrf_token = Nokogiri::HTML(response.body).at_css('meta[name="csrf-token"]')
    return csrf_token["content"] if csrf_token

    get admin_habitations_path
    Nokogiri::HTML(response.body).at_css('meta[name="csrf-token"]')&.[]("content").to_s
  end

  describe "GET /imoveis/:id" do
    it "does not preload image variants on a cached detail and still rejects unavailable properties" do
      store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(store)
      tenant = Tenant.default
      Setting.set(PublicPageCache::MODE_SETTING_KEY, "on", tenant: tenant)
      get root_path # Initialize public settings before measuring the detail cache.
      property = create(:habitation, tenant: tenant)
      property.photos.attach(io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")), filename: "photo.png", content_type: "image/png")
      get habitation_path(property)
      get habitation_path(property)
      expect(response.headers["X-Public-Page-Cache"]).to eq("hit")

      variants = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        variants << payload[:sql] if payload[:sql].to_s.include?("active_storage_variant_records")
      end
      begin
        get habitation_path(property)
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Public-Page-Cache"]).to eq("hit")
      expect(variants).to be_empty

      property.update!(exibir_no_site_flag: false)
      get habitation_path(property)
      expect(response).to redirect_to(habitations_path)
      expect(response.headers["X-Public-Page-Cache"]).not_to eq("hit")
    end

    it "renders a public habitation by slug" do
      habitation = create(:habitation, codigo: "8397", slug: "casa-em-condominio-8397")

      get habitation_path(habitation, format: :json)

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).fetch("codigo")).to eq("8397")
    end

    it "não publica título de venda quando o imóvel é de locação" do
      habitation = create(
        :habitation,
        codigo: "RENT-TITLE-#{SecureRandom.hex(4)}",
        slug: "apartamento-titulo-locacao-#{SecureRandom.hex(4)}",
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_cents: 8_500_00,
        titulo_anuncio: "Apartamento à venda com 3 dormitórios na Barra Sul"
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Apartamento para alugar com 3 dormitórios na Barra Sul")
      expect(response.body).not_to include("Apartamento à venda com 3 dormitórios na Barra Sul")
    end

    it "exibe venda e locação em blocos próprios quando o imóvel tem os dois valores" do
      habitation = create(
        :habitation,
        codigo: "DUAL-PRICE-#{SecureRandom.hex(4)}",
        slug: "apartamento-venda-locacao-#{SecureRandom.hex(4)}",
        status: "Venda e Aluguel",
        valor_venda_cents: 1_500_000_00,
        valor_locacao_cents: 8_500_00
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      page_text = Nokogiri::HTML(response.body).text.squish
      expect(page_text).to include("Valor de venda")
      expect(page_text).to include("R$ 1.500.000")
      expect(page_text).to include("Valor de locação")
      expect(page_text).to include("R$ 8.500")
    end

    it "returns 404 for a property that does not exist" do
      get "/imoveis/inexistente-999999999"
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("Imóvel não encontrado.")
    end

    it "não renderiza imóvel público de outro tenant pelo slug" do
      other_tenant = Tenant.create!(name: "Outro hab public #{SecureRandom.hex(3)}", slug: "outro-hab-public-#{SecureRandom.hex(3)}")
      habitation = create(:habitation, tenant: other_tenant, codigo: "TENANT-X", slug: "imovel-outro-tenant")

      get habitation_path(habitation)

      expect(response).to have_http_status(:not_found)
    end

    it "não encontra imóvel de outro tenant pela busca por código" do
      other_tenant = Tenant.create!(name: "Outro hab public #{SecureRandom.hex(3)}", slug: "outro-hab-public-#{SecureRandom.hex(3)}")
      create(:habitation, tenant: other_tenant, codigo: "BUSCA-X", slug: "busca-outro-tenant")

      get search_by_code_path, params: { code: "BUSCA-X" }

      expect(response).to redirect_to(habitations_path(search: "BUSCA-X"))
      expect(flash[:alert]).to include("não encontrado")
    end

    it "falls back to the trailing code when the slug changed" do
      create(:habitation, codigo: "8397", slug: "slug-atual-8397")

      get "/imoveis/casa-em-condominio-8397.json"

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).fetch("codigo")).to eq("8397")
    end

    it "treats a numeric public URL as the property code" do
      create(:habitation, codigo: "8397", slug: "casa-em-condominio-8397")

      get "/imoveis/8397.json"

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).fetch("codigo")).to eq("8397")
    end

    it "redirects unavailable habitations to the listing" do
      habitation = create(:habitation, :unavailable, codigo: "8397", slug: "casa-em-condominio-8397")

      get habitation_path(habitation)

      expect(response).to redirect_to(habitations_path)
      expect(flash[:alert]).to eq("Imóvel não encontrado ou indisponível no momento.")
    end

    it "does not render past delivery dates" do
      habitation = create(
        :habitation,
        codigo: "7677",
        slug: "apartamento-balneario-camboriu-centro-7677",
        data_entrega: 1.month.ago.to_date
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Previsão de entrega")
      expect(response.body).not_to include("Entrega")
    end

    it "does not expose a Vista photo when no local CDN attachment exists" do
      vista_url = "https://cdn.vistahost.com.br/saluteim20174/vista.imobi/fotos/123/first-property.jpg"
      habitation = create(
        :habitation,
        codigo: "OG-IMG",
        slug: "apartamento-og-image",
        pictures: [
          { "url" => vista_url, "ordem" => 1, "principal" => true }
        ]
      )
      share_link = HabitationShareLink.create!(habitation: habitation, admin_user: create(:admin_user, tenant: habitation.tenant))

      get habitation_path(habitation, share_token: share_link.token)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("vistahost.com.br")
      expect(response.body).to include(%(property="og:image" content="http://localhost/pwa-icon-512?v=))
      expect(response.body).to include(%(property="og:image:type" content="image/png"))
      expect(response.body).to include(%(property="og:image:width" content="512"))
      expect(response.body).to include(%(property="og:image:height" content="512"))
      expect(response.body).to include(%(rel="icon" type="image/png" sizes="192x192" href="/pwa-icon-192?v=))
      expect(response.body).to include(%(property="og:title" content="OG-IMG - ))
    end

    it "does not change the SEO modification date for tracking parameters alone" do
      habitation = create(:habitation, codigo: "SEO-LASTMOD", slug: "apartamento-seo-lastmod")
      Setting.set(Seo::PageTracker::AUTO_INVENTORY_SETTING, "1", tenant: habitation.tenant)
      get habitation_path(habitation)
      seo = habitation.tenant.seo_settings.find_by!(canonical_key: "property:#{habitation.codigo}")
      expect {
        get habitation_path(habitation), params: { utm_source: "google" }
      }.not_to change { seo.reload.updated_at }
    end

    it "não cria inventário SEO ao abrir imóvel por link compartilhado" do
      habitation = create(:habitation, codigo: "SEO-SHARE", slug: "apartamento-seo-share")
      share_link = HabitationShareLink.create!(habitation: habitation, admin_user: create(:admin_user, tenant: habitation.tenant))
      Setting.set(Seo::PageTracker::AUTO_INVENTORY_SETTING, "1", tenant: habitation.tenant)

      expect {
        get habitation_path(habitation, share_token: share_link.token)
      }.not_to change { SeoSetting.count }
    end

    it "does not expose a Vista-compatible external URL in social sharing metadata" do
      source = "https://cdn.vistahost.com.br//saluteim20174/vista.imobi/fotos/123/first-property.jpg"
      habitation = create(
        :habitation,
        codigo: "OG-IMG-NORMALIZED",
        slug: "apartamento-og-image-normalized",
        pictures: [{ "url" => source, "ordem" => 1, "principal" => true }]
      )
      share_link = HabitationShareLink.create!(habitation: habitation, admin_user: create(:admin_user, tenant: habitation.tenant))

      get habitation_path(habitation, share_token: share_link.token)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("vistahost.com.br")
    end

    it "uses the original locally attached photo without an on-demand social transformation" do
      habitation = create(:habitation, codigo: "OG-LOCAL", slug: "apartamento-og-local")
      habitation.update_column(:pictures, [])
      habitation.photos.attach(
        io: StringIO.new(Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2nWQAAAAASUVORK5CYII=")),
        filename: "foto-local.png",
        content_type: "image/png"
      )
      habitation.reload
      allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_attachment)
        .and_return("https://cdn.saluteimoveis.com.br/properties/foto-local.png")

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(property="og:image" content="https://cdn.saluteimoveis.com.br/properties/foto-local.png"))
      expect(response.body).to include(%(property="og:image:type" content="image/png"))
      og_image = response.body[/<meta property="og:image" content="([^"]+)"/, 1]
      expect(og_image).not_to include("/rails/active_storage/")
    end

    it "serve a galeria via redirect do storage em vez de proxy pelo Rails" do
      habitation = create(:habitation, codigo: "GAL-REDIRECT", slug: "apartamento-galeria-redirect")
      habitation.update_column(:pictures, [])
      habitation.photos.attach(
        io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")),
        filename: "foto.png",
        content_type: "image/png"
      )
      habitation.reload
      blob = habitation.photos.first.blob
      variant = blob.variant(resize_to_limit: [1200, 900], format: :webp).processed
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      Storage::PublicCdnImageUrl.new(blob).verify_variant(variant)

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      mobile_src = response.body[/data-public-gallery-mobile-src="([^"]+)"/, 1]
      expect(mobile_src).to include("/rails/active_storage/representations/redirect/")
      expect(mobile_src).not_to include("/representations/proxy/")
    end

    it "does not expose broker phone or direct whatsapp link in the responsible attendant card" do
      broker = create(:admin_user, name: "Eliane Rosa", creci: "CREI24685", phone: "(47) 99905-8447")
      habitation = create(:habitation, codigo: "BROKER-CARD", slug: "apartamento-broker-card")
      share_link = HabitationShareLink.create!(habitation: habitation, admin_user: broker)

      get habitation_path(habitation, share_token: share_link.token)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Atendimento com corretor responsável")
      expect(response.body).to include("Eliane Rosa")
      expect(response.body).to include("CREI24685")
      expect(response.body).to include("Falar com corretor")
      expect(response.body).not_to include("(47) 99905-8447")
      expect(response.body).not_to include("https://wa.me/5547999058447")
      expect(response.body).not_to include(">WhatsApp<")
    end

    it "não grava a página personalizada por cookie de compartilhamento no cache compartilhado" do
      store = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(store)
      tenant = Tenant.default
      broker = create(:admin_user, tenant: tenant, name: "Corretor Compartilhado")
      habitation = create(:habitation, tenant: tenant, codigo: "CACHE-SHARE", slug: "apartamento-cache-share")
      share_link = HabitationShareLink.create!(habitation: habitation, admin_user: broker)
      Setting.set(PublicPageCache::MODE_SETTING_KEY, "on", tenant: tenant)
      property_path = habitation_path(habitation)

      recipient = open_session do |sess|
        sess.host! "localhost"
      end
      recipient.cookies[ApplicationController::LGPD_CONSENT_COOKIE] = "accepted"
      recipient.get("#{property_path}?share_token=#{share_link.token}")
      expect(recipient.response).to have_http_status(:ok)
      expect(recipient.response.body).to include("Corretor Compartilhado")

      recipient.get(property_path)
      expect(recipient.response).to have_http_status(:ok)
      expect(recipient.response.headers["X-Public-Page-Cache"]).to be_nil
      expect(recipient.response.headers["Cache-Control"]).to include("no-store")
      expect(recipient.response.body).to include("Corretor Compartilhado")
      expect(recipient.response.body).to include(%(data-share-token="#{share_link.token}"))

      generic = open_session do |sess|
        sess.host! "localhost"
      end
      generic.cookies[ApplicationController::LGPD_CONSENT_COOKIE] = "accepted"
      generic.get(property_path)
      expect(generic.response).to have_http_status(:ok)
      expect(generic.response.headers["X-Public-Page-Cache"]).to eq("miss")
      expect(generic.response.body).not_to include("Corretor Compartilhado")
      expect(generic.response.body).not_to include(share_link.token)
    end

    it "creates a tracked share link for a public property in the authenticated tenant" do
      admin = create(:admin_user)
      habitation = create(:habitation, tenant: admin.tenant, codigo: "SHARE-OK", slug: "share-ok")
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(habitation))

      post share_link_habitation_path(habitation), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch("url")).to include("/i/")
      expect(URI.parse(response.parsed_body.fetch("url")).query).to be_nil
    end

    it "creates a tracked share link for rental statuses imported with locação variants" do
      admin = create(:admin_user)
      habitation = create(
        :habitation,
        tenant: admin.tenant,
        codigo: "SHARE-RENT-VARIANT",
        slug: "share-rent-variant",
        status: "Locação anual",
        valor_venda_cents: 0,
        valor_locacao_cents: 4_925_00
      )
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(habitation))

      post share_link_habitation_path(habitation), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch("url")).to include("/i/")
    end

    it "uses explicit id lookup for tracked share links when another property has the same numeric code" do
      admin = create(:admin_user)
      target = create(
        :habitation,
        tenant: admin.tenant,
        codigo: "SHARE-RENT-ID",
        slug: nil,
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_cents: 4_925_00
      )
      create(
        :habitation,
        :unavailable,
        tenant: admin.tenant,
        codigo: target.id.to_s,
        slug: "property-with-colliding-code",
        status: "Vendido terceiros",
        valor_vendido_terceiros_cents: 850_000_00
      )
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(target.id, lookup: "id"))

      post share_link_habitation_path(target.id, lookup: "id"), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:ok)
      shared_url = response.parsed_body.fetch("url")
      expect(shared_url).to include("/i/")
      expect(URI.parse(shared_url).query).to be_nil
      token = URI.parse(shared_url).path.split("/")[2]

      sign_out admin
      get habitation_path(target.id, lookup: "id", share_token: token)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(target.display_title)
    end

    it "accepts legacy id lookup values emitted by admin share buttons" do
      admin = create(:admin_user)
      target = create(
        :habitation,
        tenant: admin.tenant,
        codigo: "SHARE-LEGACY-ID",
        slug: nil,
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_cents: 4_925_00
      )
      create(
        :habitation,
        :unavailable,
        tenant: admin.tenant,
        codigo: target.id.to_s,
        slug: "legacy-lookup-code-collision",
        status: "Vendido terceiros",
        valor_vendido_terceiros_cents: 850_000_00
      )
      sign_in admin

      post share_link_habitation_path(target.id, lookup: "id:1"), as: :json

      expect(response).to have_http_status(:ok)
      shared_url = response.parsed_body.fetch("url")
      expect(shared_url).to include("/i/")
      expect(URI.parse(shared_url).query).to be_nil
    end

    it "creates a tracked share link for priced sale properties with operational status" do
      admin = create(:admin_user)
      habitation = create(
        :habitation,
        tenant: admin.tenant,
        codigo: "SHARE-SALE-OP",
        slug: "share-sale-operational",
        status: "Liberar site",
        valor_venda_cents: 900_000_00,
        valor_locacao_cents: 0
      )
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(habitation))

      post share_link_habitation_path(habitation), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch("url")).to include("/i/")
    end

    it "creates a tracked share link even while the local property photo is not public yet" do
      admin = create(:admin_user)
      habitation = create(:habitation, tenant: admin.tenant, codigo: "SHARE-PENDING", slug: "share-pending")
      habitation.update_column(:pictures, [])
      habitation.photos.attach(
        io: StringIO.new(Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2nWQAAAAASUVORK5CYII=")),
        filename: "foto-pendente.png",
        content_type: "image/png"
      )
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(habitation))

      allow(Storage::PublicPropertyPhoto).to receive(:publish_attachment!).and_return(true)
      allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_attachment).and_return("https://cdn.saluteimoveis.com.br/foto-pendente.png")
      allow_any_instance_of(HabitationsController).to receive(:social_image_url_accessible?).and_return(false)

      post share_link_habitation_path(habitation), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:ok)
      expect(HabitationShareLink.find_by!(habitation: habitation).admin_user).to eq(admin)
    end

    it "creates a private tracked link for an unavailable property without making its plain URL public" do
      admin = create(:admin_user)
      habitation = create(:habitation, :unavailable, tenant: admin.tenant, codigo: "SHARE-OFF", slug: "share-off")
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(habitation))

      post share_link_habitation_path(habitation), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:ok)
      shared_url = response.parsed_body.fetch("url")
      token = URI.parse(shared_url).path.split("/")[2]

      sign_out admin
      get habitation_path(habitation)
      expect(response).to redirect_to(habitations_path)

      get habitation_path(habitation, share_token: token)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(habitation.display_title)
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "shares a daily rental without publishing its private URL" do
      admin = create(:admin_user)
      habitation = create(:habitation, :unavailable, tenant: admin.tenant, codigo: "DAILY-SHARE", status: "Diária", valor_venda_cents: nil, valor_locacao_cents: 300_000)
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(habitation))

      post share_link_habitation_path(habitation), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:ok)
      shared_url = response.parsed_body.fetch("url")
      sign_out admin
      get URI.parse(shared_url).request_uri
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("/dia")
      expect(habitation.reload.exibir_no_site_flag).to be(false)
    end

    it "does not create a tracked share link for a suspended property" do
      admin = create(:admin_user)
      habitation = create(:habitation, :unavailable, tenant: admin.tenant, codigo: "SHARE-DAY", slug: "share-day", status: "Suspenso", motivo_suspensao: "Fora de pauta")
      sign_in admin
      csrf_token = csrf_token_from(habitation_path(habitation))

      post share_link_habitation_path(habitation), headers: { "X-CSRF-Token" => csrf_token }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body.fetch("error")).to include("Venda, Aluguel ou Diária")
      expect(HabitationShareLink.where(habitation: habitation)).not_to exist
    end

    it "does not allow an existing share token to expose a suspended property" do
      admin = create(:admin_user)
      habitation = create(:habitation, :unavailable, tenant: admin.tenant, codigo: "SHARE-DAY-TOKEN", slug: "share-day-token", status: "Suspenso", motivo_suspensao: "Fora de pauta")
      share_link = HabitationShareLink.create!(habitation: habitation, admin_user: admin)

      get habitation_path(habitation, share_token: share_link.token)
      expect(response).to redirect_to(habitations_path)
    end

    it "uses the versioned shared URL as og:url while keeping a clean canonical URL" do
      habitation = create(:habitation, codigo: "SHARE-OG", slug: "share-og")
      share_link = HabitationShareLink.create!(habitation: habitation, admin_user: create(:admin_user, tenant: habitation.tenant))
      shared_path = habitation_path(habitation, share_token: share_link.token, preview: 123)

      get shared_path

      expect(response.body).to include(%(property="og:url" content="#{ERB::Util.html_escape("http://localhost#{shared_path}")}"))
      expect(response.body).to include(%(rel="canonical" href="http://localhost#{habitation_path(habitation)}"))
    end

    it "replaces past delivery dates with ready-to-move status when marked as ready" do
      habitation = create(
        :habitation,
        codigo: "7677",
        slug: "apartamento-balneario-camboriu-centro-7677",
        data_entrega: 1.month.ago.to_date,
        situacao: "Pronto para Morar"
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Previsão de entrega")
      expect(response.body).not_to include("Entrega")
      expect(response.body).to include("Situação")
      expect(response.body).to include("Pronto para morar")
    end

    it "renders future delivery dates with the full year" do
      habitation = create(
        :habitation,
        codigo: "7678",
        slug: "apartamento-balneario-camboriu-centro-7678",
        data_entrega: Date.new(2027, 2, 1)
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Previsão de entrega")
      expect(response.body).to include("01 de Fevereiro de 2027")
    end

    it "renders the RealEstateListing JSON-LD in the document head" do
      habitation = create(
        :habitation,
        codigo: "8397",
        slug: "casa-em-condominio-8397",
        cidade: "Balneário Camboriú",
        uf: "SC",
        dormitorios_qtd: 3,
        banheiros_qtd: 2
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)
      script = document.at_css("head script[type='application/ld+json']")
      payload = JSON.parse(script.text)

      expect(payload["@type"]).to eq("RealEstateListing")
      expect(payload["identifier"]).to eq("8397")
      expect(payload["url"]).to eq("http://localhost/imoveis/casa-em-condominio-8397")
      expect(document.css("body script[type='application/ld+json']")).to be_empty
    end

    it "renders public aggregate rating when configured" do
      habitation = create(
        :habitation,
        codigo: "RATING-#{SecureRandom.hex(6)}",
        slug: "apartamento-com-rating",
        public_rating_value: 5.0,
        public_rating_count: 4,
        public_rating_source: "Avaliação editorial"
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)
      payload = JSON.parse(document.at_css("head script[type='application/ld+json']").text)

      expect(payload.fetch("aggregateRating")).to include(
        "@type" => "AggregateRating",
        "ratingValue" => "5.00",
        "ratingCount" => 4
      )
      expect(document.text.squish).to include("5,0", "(4 avaliações)")
    end

    it "adds readable spacing to plain text descriptions without spaces after punctuation" do
      habitation = create(
        :habitation,
        codigo: "DESC-SPACE",
        slug: "descricao-espacada",
        descricao_web: "Primeira frase.Segunda frase!Terceira frase?"
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Primeira frase. Segunda frase! Terceira frase?")
    end

    it "splits a long single-block rich text description into readable paragraphs" do
      long_description = [
        "Este apartamento localizado em Barra Norte apresenta uma área privativa ampla e bem distribuída.",
        "A unidade conta com quatro suítes e ambientes planejados para conforto e privacidade.",
        "O condomínio disponibiliza piscina coletiva, sala fitness, salão de festas e portaria vinte e quatro horas.",
        "A localização é estratégica e oferece acesso facilitado à orla, serviços, comércio e opções de lazer.",
        "Para obter mais detalhes sobre esta oportunidade, entre em contato com nossa equipe especializada.",
        "A Salute Imóveis está localizada em Balneário Camboriú e atende compradores e vendedores com acompanhamento consultivo.",
        "O imóvel reúne características importantes para quem busca praticidade, segurança e uma rotina próxima ao mar.",
        "Os valores e as condições comerciais podem sofrer alteração sem aviso prévio conforme disponibilidade."
      ].join(" ")
      habitation = create(
        :habitation,
        codigo: "DESC-RICH",
        slug: "descricao-rica",
        pictures: [{ "url" => public_photo_url("descricao.jpg") }],
        descricao_web: %(<div class="trix-content"><div>#{long_description}</div></div>)
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)
      description_section = document.css("section").detect { |section| section.text.include?("Descrição") && section.text.include?("Este apartamento localizado") }
      paragraphs = description_section.css("p").map { |paragraph| paragraph.text.squish }
      collapsible_description = description_section.at_css("[data-controller='collapsible-text']")
      toggle = collapsible_description.at_css("button.public-collapsible-text__toggle")

      expect(paragraphs.size).to be >= 2
      expect(paragraphs.join(" ")).to include("Este apartamento localizado em Barra Norte")
      expect(paragraphs.join(" ")).to include("A Salute Imóveis está localizada em Balneário Camboriú")
      expect(collapsible_description.at_css(".public-collapsible-text__content")["id"]).to be_present
      expect(toggle.text.squish).to eq("Ler mais")
      expect(toggle["aria-controls"]).to eq(collapsible_description.at_css(".public-collapsible-text__content")["id"])
    end

    it "does not show the development name in unit details" do
      development = create(:habitation, codigo: "DEV-UNIT", tipo: "Empreendimento", nome_empreendimento: "Residencial Oculto")
      unit = create(
        :habitation,
        codigo: "UNIT-DETAIL",
        slug: "unidade-sem-empreendimento",
        codigo_empreendimento: development.codigo,
        nome_empreendimento: "Residencial Oculto",
        titulo_anuncio: "Apartamento unidade",
        address_attributes: {
          logradouro: "Rua Unidade",
          numero: "101",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC"
        }
      )

      get habitation_path(unit)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Residencial Oculto")
    end

    it "does not expose the condominium name in regular property details" do
      habitation = create(
        :habitation,
        codigo: "PUBLIC-NO-CONDO",
        slug: "publico-sem-condominio",
        nome_empreendimento: "Blue Sky Residence",
        titulo_anuncio: "Apartamento à venda 3 suítes"
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Blue Sky Residence")
      expect(response.body).not_to include("Empreendimento</p>")
    end

    it "shows included taxes instead of strategic placeholder condominium and IPTU values" do
      habitation = create(
        :habitation,
        codigo: "TAX-INCLUDED",
        slug: "taxas-inclusas",
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_cents: 5_000_00,
        valor_condominio_cents: 1,
        valor_iptu_cents: 100
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Taxas inclusas")
      expect(response.body).not_to include("R$ 0,01")
      expect(response.body).not_to include("R$ 1,00")
      expect(response.body).not_to include("Total mensal")
    end

    it "shows the monthly rent total with condominium and IPTU on the public details page" do
      habitation = create(
        :habitation,
        codigo: "RENT-TOTAL",
        slug: "locacao-total-mensal",
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_cents: 4_900_00,
        valor_condominio_cents: 672_63,
        valor_iptu_cents: 126_62
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      page_text = Nokogiri::HTML(response.body).text.squish
      expect(page_text).to include("Aluguel", "R$ 4.900")
      expect(page_text).to include("Condomínio", "R$ 672,63")
      expect(page_text).to include("IPTU", "R$ 126,62")
      expect(page_text).to include("Total mensal", "R$ 5.699,25")
    end

    it "shows reduced rent in the public details page" do
      habitation = create(
        :habitation,
        codigo: "RENT-DISCOUNT",
        slug: "locacao-reduzida",
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_anterior_cents: 6_000_00,
        valor_locacao_cents: 5_000_00
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      page_text = Nokogiri::HTML(response.body).text.squish
      expect(page_text).to include("Locação com preço reduzido")
      expect(page_text).to include("R$ 6.000")
      expect(page_text).to include("R$ 5.000")
    end

    it "does not show a stale monthly total when reduced rent has no visible taxes" do
      habitation = create(
        :habitation,
        codigo: "RENT-DISCOUNT-NO-TAXES",
        slug: "locacao-reduzida-sem-taxas",
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_anterior_cents: 5_000_00,
        valor_locacao_cents: 4_300_00,
        valor_total_aluguel_cents: 5_000_00
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      page_text = Nokogiri::HTML(response.body).text.squish
      expect(page_text).to include("Locação com preço reduzido")
      expect(page_text).to include("R$ 4.300")
      expect(page_text).not_to include("Total mensal")
      expect(page_text).not_to include("R$ 5.000,00")
    end

    it "shows recalculated monthly total when reduced rent has condominium and IPTU" do
      habitation = create(
        :habitation,
        codigo: "RENT-DISCOUNT-TOTAL",
        slug: "locacao-reduzida-total",
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_anterior_cents: 7_600_00,
        valor_locacao_cents: 7_000_00,
        valor_condominio_cents: 1_350_00,
        valor_iptu_cents: 450_00,
        valor_total_aluguel_cents: 7_500_00,
        valor_promocional_cents: 7_000_00
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      page_text = Nokogiri::HTML(response.body).text.squish
      expect(page_text).to include("Locação com preço reduzido")
      expect(page_text).to include("Total mensal", "R$ 8.800,00")
      expect(page_text).not_to include("R$ 7.500,00")
      expect(page_text).not_to include("Valor promocional")
    end

    it "posiciona o preço antes das características e da descrição" do
      habitation = create(:habitation, codigo: "FIRST-FOLD", slug: "primeira-dobra", area_total_m2: 100, dormitorios_qtd: 1)

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      price_position = response.body.index("public-habitations-show__price-card")
      features_position = response.body.index("public-habitations-show__features")
      description_position = response.body.index("public-habitations-show__description")
      expect(price_position).to be < features_position
      expect(price_position).to be < description_position
    end

    it "divulga somente a área privativa no detalhe e nos dados estruturados" do
      habitation = create(
        :habitation,
        codigo: "PRIVATE-AREA",
        slug: "area-privativa-publica",
        area_privativa_m2: 82,
        area_total_m2: 137
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      features_text = page.at_css(".public-habitations-show__features")&.text&.squish
      listing_schema = page.css('script[type="application/ld+json"]')
        .filter_map { |node| JSON.parse(node.text) rescue nil }
        .find { |schema| schema["@type"] == "RealEstateListing" }

      expect(features_text).to include("82 m²")
      expect(features_text).not_to include("137 m²")
      expect(listing_schema.dig("floorSize", "value")).to eq(82.0)
    end

    it "não usa a área total como fallback público" do
      habitation = create(
        :habitation,
        codigo: "TOTAL-ONLY",
        slug: "somente-area-total",
        area_privativa_m2: nil,
        area_total_m2: 137,
        dormitorios_qtd: 0,
        suites_qtd: 0,
        vagas_qtd: 0
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("public-habitations-show__features")
    end

    it "usa a área total no detalhe público quando o imóvel é terreno" do
      habitation = create(
        :habitation,
        codigo: "LAND-AREA",
        slug: "terreno-area-total-publica",
        categoria: "Terreno",
        area_privativa_m2: nil,
        area_total_m2: 252,
        dormitorios_qtd: 0,
        suites_qtd: 0,
        vagas_qtd: 0
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      features_text = page.at_css(".public-habitations-show__features")&.text&.squish
      listing_schema = page.css('script[type="application/ld+json"]')
        .filter_map { |node| JSON.parse(node.text) rescue nil }
        .find { |schema| schema["@type"] == "RealEstateListing" }

      expect(features_text).to include("252 m²")
      expect(listing_schema.dig("floorSize", "value")).to eq(252.0)
    end

    it "omite características sem valor informado" do
      habitation = create(:habitation, codigo: "NO-FEATURES", slug: "sem-caracteristicas", area_total_m2: 0, dormitorios_qtd: 0, suites_qtd: 0, vagas_qtd: 0)

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("public-habitations-show__features")
    end

    it "renderiza a primeira dobra mobile com galeria interativa e ações" do
      habitation = create(:habitation, codigo: "MOBILE-FOLD", slug: "mobile-fold")

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("public-gallery-mobile")
      expect(response.body).to include("public-habitations-show__gallery-counter")
      expect(response.body).to include("data-public-gallery-mobile-src")
      expect(response.body).to include("data-public-gallery-mobile-srcset")
      expect(response.body).not_to include("public-habitations-show__gallery-arrow")
      expect(response.body).to include("Tenho interesse")
      expect(response.body).not_to include("Agendar visita")
      expect(response.body).to include("Condições de pagamento")
      expect(response.body).to include("public-habitations-show__price-code-value")
      # 2 CTAs x 2 price cards (mobile/desktop) + atalho "Condições de pagamento"
      # + "Quero falar com um especialista" do simulador de financiamento.
      expect(response.body.scan('data-require-lead-form="true"').size).to eq(6)
    end

    it "inclui todas as fotos no lightbox e mantém srcset apenas nas fotos visíveis" do
      habitation = create(:habitation, codigo: "MEDIA-BACKLOG", slug: "media-backlog")
      image = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2nWQAAAAASUVORK5CYII=")

      14.times do |index|
        habitation.photos.attach(
          io: StringIO.new(image),
          filename: "foto-#{index}.png",
          content_type: "image/png"
        )
      end

      allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_attachment) do |attachment|
        "https://cdn.saluteimoveis.com.br/#{attachment.blob.key}"
      end
      allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob) do |blob|
        "https://cdn.saluteimoveis.com.br/#{blob.key}"
      end
      allow(Storage::TransformVariantJob).to receive(:perform_later)

      get habitation_path(habitation)

      html = Nokogiri::HTML(response.body)
      hidden_gallery_links = html.css('a.hidden[data-fancybox="property-gallery"]')
      visible_gallery_links = html.css('.public-habitations-show__gallery-thumb[data-fancybox="property-gallery"]')

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ver 14 fotos")
      expect(visible_gallery_links.size).to eq(4)
      expect(visible_gallery_links).to all(satisfy { |link| link["data-public-gallery-mobile-srcset"].present? })
      expect(hidden_gallery_links.size).to eq(9)
      expect(hidden_gallery_links).to all(satisfy { |link| link["data-public-gallery-mobile-srcset"].blank? })
      expect(Storage::TransformVariantJob).to have_received(:perform_later).at_most(40).times
    end

    it "inclui fotos do empreendimento vinculado no contador e lightbox público da unidade" do
      development = create(
        :habitation,
        codigo: "DEV-PUBLIC-MEDIA",
        tipo: "Empreendimento",
        pictures: [
          { "url" => public_photo_url("lazer-1.jpg") },
          { "url" => public_photo_url("lazer-2.jpg") }
        ]
      )
      habitation = create(
        :habitation,
        codigo: "UNIT-PUBLIC-MEDIA",
        slug: "unit-public-media",
        codigo_empreendimento: development.codigo,
        use_development_photos_flag: true,
        pictures: [
          { "url" => public_photo_url("unidade-1.jpg") },
          { "url" => public_photo_url("unidade-2.jpg") },
          { "url" => public_photo_url("unidade-3.jpg") }
        ]
      )

      get habitation_path(habitation)

      html = Nokogiri::HTML(response.body)
      gallery_links = html.css('[data-fancybox="property-gallery"]')

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ver 5 fotos")
      gallery_filenames = gallery_links.map { |link| File.basename(URI.parse(link["href"]).path) }
      expect(gallery_filenames).to include("lazer-1.jpg", "lazer-2.jpg")
    end

    it "expõe a página pública de favoritos" do
      get favorite_habitations_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("public-favorites")
      expect(response.body).to include("Imóveis favoritos")
      expect(response.body).to include('data-public-tenant-slug="default"')
    end

    it "não envia as coordenadas exatas no modo aproximado" do
      habitation = create(
        :habitation,
        codigo: "MAP-APPROXIMATE",
        slug: "mapa-aproximado",
        address_attributes: {
          logradouro: "Avenida Brasil",
          numero: "1000",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC",
          latitude: -26.9906000,
          longitude: -48.6348000
        }
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Região aproximada, num raio de")
      expect(response.body).to include("Abrir no mapa")
      expect(response.body).not_to include("Abrir no Google")
      expect(response.body).not_to include("-26.9906000")
      expect(response.body).not_to include("-48.6348000")
    end

    it "oculta completamente o mapa quando configurado no imóvel" do
      habitation = create(
        :habitation,
        codigo: "MAP-HIDDEN",
        slug: "mapa-oculto",
        public_map_display_mode: "hidden",
        address_attributes: {
          logradouro: "Avenida Brasil",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC",
          latitude: -26.9906000,
          longitude: -48.6348000
        }
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("localizacao-imovel")
      document = Nokogiri::HTML(response.body)
      expect(document.at_css('[data-controller~="public-property-map"]')).to be_nil
    end

    it "mantém a localização textual quando o mapa não tem coordenadas mas não está oculto" do
      habitation = create(
        :habitation,
        codigo: "MAP-ADDRESS",
        slug: "endereco-sem-mapa",
        public_map_display_mode: "exact",
        address_attributes: {
          logradouro: "Avenida Brasil",
          numero: "1000",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC",
          latitude: nil,
          longitude: nil
        }
      )
      habitation.update_columns(latitude: nil, longitude: nil)

      get habitation_path(habitation)

      document = Nokogiri::HTML(response.body)
      location_card = document.at_css("#endereco-imovel")

      expect(response).to have_http_status(:ok)
      expect(document.at_css("#localizacao-imovel")).to be_nil
      expect(location_card.text.squish).to include("Avenida Brasil, 1000 - Centro - Balneário Camboriú - SC")
    end

    it "exibe condições comerciais compactas junto ao preço" do
      habitation = create(
        :habitation,
        codigo: "CONDITIONS",
        slug: "condicoes-comerciais",
        aceita_financiamento_flag: true,
        aceita_parcelamento_flag: true,
        numero_prestacoes: 36,
        aceita_permuta_flag: true,
        valor_promocional_cents: 900_000_00
      )

      get habitation_path(habitation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Financiamento", "Até 36 parcelas", "Permuta", "Valor promocional")
    end

    it "não mistura condições comerciais no bloco público de características" do
      habitation = create(
        :habitation,
        codigo: "FEATURE-COMMERCIAL",
        slug: "caracteristicas-comerciais",
        aceita_permuta_flag: true,
        caracteristicas: ["Aceita Permuta", "Churrasqueira"]
      )

      get habitation_path(habitation)

      document = Nokogiri::HTML(response.body)
      amenities = document.css(".public-habitations-show__amenities").text.squish

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Permuta")
      expect(amenities).to include("Churrasqueira")
      expect(amenities).not_to include("Aceita Permuta")
    end
  end

  describe "GET /empreendimento/:id" do
    it "renders development SEO with the canonical development URL" do
      suffix = SecureRandom.hex(4)
      development = create(
        :habitation,
        codigo: "SEO-EPIC-#{suffix}",
        slug: "epic-tower-#{suffix}",
        tipo: "Empreendimento",
        nome_empreendimento: "Epic Tower",
        endereco: "Avenida Atlântica",
        valor_venda_cents: 0,
        public_rating_value: 5.0,
        public_rating_count: 4,
        pictures: [],
        fotos_empreendimento: [{ "url" => public_photo_url("epic-tower.jpg") }],
        address_attributes: {
          logradouro: "Avenida Atlântica",
          numero: "4700",
          bairro: "Barra Sul",
          cidade: "Balneário Camboriú",
          uf: "SC",
          cep: "88330-024"
        }
      )
      create(
        :habitation,
        codigo_empreendimento: development.codigo,
        dormitorios_qtd: 4,
        suites_qtd: 4,
        vagas_qtd: 4,
        area_privativa_m2: 298
      )

      get empreendimento_details_path(development)

      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)

      expect(document.at_css("title").text).to include("Epic Tower em Barra Sul, Balneário Camboriú")
      expect(document.at_css("title").text).not_to start_with("3 -")
      expect(document.at_css("link[rel='canonical']")["href"]).to eq("http://localhost#{empreendimento_details_path(development)}")
      expect(document.at_css("meta[name='description']")["content"]).to include("Epic Tower")
      graph = JSON.parse(document.at_css("script[type='application/ld+json']").text).fetch("@graph")
      development_payload = graph.detect { |entry| entry["@type"] == "ApartmentComplex" }
      expect(development_payload.fetch("aggregateRating")).to include(
        "@type" => "AggregateRating",
        "ratingValue" => "5.00",
        "ratingCount" => 4
      )
      expect(document.text.squish).to include(
        "Epic Tower em Barra Sul, Balneário Camboriú - SC",
        "5,0",
        "(4 avaliações)",
        "Unidades disponíveis com 298 m², 4 suítes e 4 vagas.",
        "Perguntas frequentes sobre Epic Tower"
      )
    end

    it "renders the development description collapsed with an expandable trigger" do
      development = create(
        :habitation,
        codigo: "DEV-DESC",
        tipo: "Empreendimento",
        nome_empreendimento: "Residencial Descrição",
        valor_venda_cents: 0,
        descricao_web: "Empreendimento com lazer completo, localização estratégica e plantas pensadas para conforto."
      )

      get empreendimento_details_path(development)

      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)
      about_section = document.css("section").detect { |section| section.text.include?("Sobre o Empreendimento") }
      collapsible_description = about_section.at_css("[data-controller='collapsible-text']")
      toggle = collapsible_description.at_css("button.public-collapsible-text__toggle")

      expect(collapsible_description).to be_present
      expect(collapsible_description.at_css(".public-collapsible-text__content").text.squish).to include("Empreendimento com lazer completo")
      expect(toggle.text.squish).to eq("Ler mais")
      expect(toggle["aria-controls"]).to eq(collapsible_description.at_css(".public-collapsible-text__content")["id"])
    end

    it "serve o hero do empreendimento via redirect do storage em vez de proxy pelo Rails" do
      development = create(
        :habitation,
        codigo: "DEV-REDIRECT",
        slug: "empreendimento-redirect",
        tipo: "Empreendimento",
        nome_empreendimento: "Residencial Redirect"
      )
      development.update_column(:pictures, [])
      development.photos.attach(
        io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")),
        filename: "foto.png",
        content_type: "image/png"
      )
      development.reload
      blob = development.photos.first.blob
      variant = blob.variant(resize_to_limit: [1920, 1080], format: :webp).processed
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      Storage::PublicCdnImageUrl.new(blob).verify_variant(variant)

      get empreendimento_details_path(development)

      expect(response).to have_http_status(:ok)
      hero_src = Nokogiri::HTML(response.body).at_css(".public-development-show__hero img")["src"]
      expect(hero_src).to include("/rails/active_storage/representations/redirect/")
      expect(hero_src).not_to include("/representations/proxy/")
    end

    it "redirects the property URL for developments to the canonical development URL" do
      suffix = SecureRandom.hex(4)
      development = create(
        :habitation,
        codigo: "DEV-CANON-#{suffix}",
        slug: "empreendimento-canonico-#{suffix}",
        tipo: "Empreendimento",
        nome_empreendimento: "Empreendimento Canônico",
        valor_venda_cents: 0
      )

      get habitation_path(development, share_token: "abc")

      expect(response).to redirect_to("#{empreendimento_details_path(development)}?share_token=abc")
      expect(response).to have_http_status(:moved_permanently)
    end

    it "uses the development name as the public URL slug" do
      development = create(
        :habitation,
        codigo: "4652",
        slug: nil,
        tipo: "Empreendimento",
        nome_empreendimento: "Nome do Empreendimento",
        valor_venda_cents: 0,
        pictures: [],
        fotos_empreendimento: [{ "url" => public_photo_url("development.jpg") }]
      )

      expect(development.slug).to eq("nome-do-empreendimento")
      expect(empreendimento_details_path(development)).to eq("/empreendimento/nome-do-empreendimento")

      get empreendimento_details_path(development)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Nome do Empreendimento")
    end

    it "keeps legacy development URLs with a trailing code working" do
      development = create(
        :habitation,
        codigo: "4652",
        slug: "nome-do-empreendimento",
        tipo: "Empreendimento",
        nome_empreendimento: "Nome do Empreendimento",
        valor_venda_cents: 0,
        pictures: [],
        fotos_empreendimento: [{ "url" => public_photo_url("development.jpg") }]
      )

      get "/empreendimento/empreendimento-balneario-camboriu-centro-4652"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(development.nome_empreendimento)
    end

    it "resume as unidades pela faixa de área privativa" do
      development = create(
        :habitation,
        codigo: "DEV-PRIVATE-AREA",
        tipo: "Empreendimento",
        nome_empreendimento: "Empreendimento Área Privativa",
        valor_venda_cents: 0
      )
      create(
        :habitation,
        codigo_empreendimento: development.codigo,
        area_privativa_m2: 80,
        area_total_m2: 125
      )
      create(
        :habitation,
        codigo_empreendimento: development.codigo,
        area_privativa_m2: 100,
        area_total_m2: 160
      )

      get empreendimento_details_path(development)

      expect(response).to have_http_status(:ok)
      page_text = Nokogiri::HTML(response.body).text.squish
      expect(page_text).to include("80m² a 100m²", "Área privativa")
      expect(page_text).not_to include("125m² a 160m²", "Área Total")
    end
  end

  describe "POST /imoveis/:id/schedule_visit" do
    it "normaliza telefone do agendamento antes de enviar webhook" do
      habitation = create(:habitation, codigo: "VISIT-PHONE", slug: "imovel-visita-phone")

      expect(WebhookService).to receive(:send_form_data).with(
        "property_visit_form",
        hash_including(
          "phone" => "5547999729441",
          property_code: "VISIT-PHONE",
          property_title: habitation.display_title
        ),
        request: kind_of(ActionDispatch::Request)
      )

      post schedule_visit_habitation_path(habitation), params: {
        name: "Cliente Visita",
        email: "cliente@example.com",
        phone: "47 9972-9441",
        preferred_date: "2026-07-20",
        preferred_time: "10:00",
        message: "Quero visitar"
      }

      expect(response).to redirect_to(habitation_path(habitation))
    end
  end

  describe "GET /imoveis" do
    it "renders and applies the public development advanced filter" do
      development = create(
        :habitation,
        codigo: "DEV-FILTRO-PUBLICO",
        tipo: "Empreendimento",
        nome_empreendimento: "Atlântico Residence",
        valor_venda_cents: 0,
        pictures: [],
        fotos_empreendimento: [{ "url" => public_photo_url("development.jpg") }]
      )
      matching_unit = create(
        :habitation,
        codigo: "UNIT-ATLANTICO",
        titulo_anuncio: "Unidade no Atlântico",
        codigo_empreendimento: development.codigo,
        nome_empreendimento: development.nome_empreendimento
      )
      outside = create(
        :habitation,
        codigo: "UNIT-OUTRO",
        titulo_anuncio: "Unidade fora do filtro",
        nome_empreendimento: "Outro Residencial"
      )

      get habitations_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Empreendimento")
      expect(response.body).to include('name="development"')

      get habitations_path(development: "Atlantico", format: :json)

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching_unit.codigo)
      expect(codes).not_to include(outside.codigo)
      expect(codes).not_to include(development.codigo)
    end

    it "does not list developments" do
      development = create(
        :habitation,
        codigo: "9001",
        slug: "empreendimento-9001",
        tipo: "Empreendimento",
        nome_empreendimento: "Vista Atlântico",
        valor_venda_cents: 0,
        pictures: [],
        fotos_empreendimento: [{ "url" => public_photo_url("development.jpg") }]
      )
      create(
        :habitation,
        codigo: "9002",
        codigo_empreendimento: development.codigo,
        address_attributes: {
          logradouro: "Rua Unidade",
          numero: "102",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC"
        }
      )

      get habitations_path(format: :json)

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include("9002")
      expect(codes).not_to include("9001")
    end

    it "does not return developments even with category=Empreendimento" do
      development = create(
        :habitation,
        codigo: "9001",
        slug: "empreendimento-9001",
        tipo: "Empreendimento",
        nome_empreendimento: "Vista Atlântico",
        valor_venda_cents: 0,
        pictures: [],
        fotos_empreendimento: [{ "url" => public_photo_url("development.jpg") }]
      )
      create(
        :habitation,
        codigo: "9002",
        codigo_empreendimento: development.codigo,
        address_attributes: {
          logradouro: "Rua Unidade",
          numero: "103",
          bairro: "Centro",
          cidade: "Balneário Camboriú",
          uf: "SC"
        }
      )

      get habitations_path(category: "Empreendimento", format: :json)

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to be_empty
    end

    it "does not list DWV development records without a type" do
      create(
        :habitation,
        codigo: "DWV-625786",
        slug: "apartamento-dwv-625786",
        tipo: nil,
        categoria: "Apartamento",
        titulo_anuncio: "NF Raro By Sierra",
        imovel_dwv: "Sim",
        situacao: "Pré Lançamento"
      )

      get habitations_path(format: :json)

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).not_to include("DWV-625786")
    end

    it "filters listing requests with array params sent by the home search" do
      matching = create(
        :habitation,
        codigo: "9101",
        categoria: "Apartamento",
        valor_venda_cents: 1_000_000_00,
        valor_locacao_cents: 0
      ).tap { |habitation| habitation.address.update!(cidade: "Balneário Camboriú", bairro: "Centro") }
      create(
        :habitation,
        codigo: "9102",
        categoria: "Casa",
        valor_venda_cents: 1_000_000_00,
        valor_locacao_cents: 0
      ).tap { |habitation| habitation.address.update!(cidade: "Balneário Camboriú", bairro: "Centro") }
      create(
        :habitation,
        codigo: "9103",
        categoria: "Apartamento",
        valor_venda_cents: 1_000_000_00,
        valor_locacao_cents: 0
      ).tap { |habitation| habitation.address.update!(cidade: "Itajaí", bairro: "Centro") }

      get habitations_path(
        category: ["Apartamento"],
        city: ["Centro - Balneário Camboriú"],
        transaction_type: "venda",
        format: :json
      )

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching.codigo)
      expect(codes).not_to include("9102", "9103")
    end

    it "aplica quadra mar e frente mar na URL compartilhada e na query string" do
      front = create(:habitation, frente_mar_avenida_atlantica_flag: true)
      block = create(:habitation, quadra_mar_flag: true)
      create(:habitation, vista_frente_mar_flag: true,
        descricao_web: "Próximo a imóveis frente mar, duas quadras do mar",
        searchable_features: "Duas quadras do mar")

      { "frente-mar" => front, "quadra-mar" => block }.each do |slug, matching|
        get "/imoveis/venda/balneario-camboriu/#{slug}", params: { sort: "price_asc", format: :json }
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.map { |item| item.fetch("codigo") }).to eq([matching.codigo])

        get habitations_path, params: { characteristics: [slug.tr('-', '_')], format: :json }
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.map { |item| item.fetch("codigo") }).to eq([matching.codigo])
      end
    end

    it "accepts friendly public search urls while keeping the query-string listing compatible" do
      matching = create(
        :habitation,
        codigo: "9151",
        categoria: "Apartamento",
        valor_venda_cents: 1_000_000_00,
        valor_locacao_cents: 0,
        vista_frente_mar_flag: true,
        mobiliado_flag: true
      ).tap { |habitation| habitation.address.update!(cidade: "Balneário Camboriú", bairro: "Centro") }
      create(
        :habitation,
        codigo: "9152",
        categoria: "Casa",
        valor_venda_cents: 1_000_000_00,
        valor_locacao_cents: 0,
        vista_frente_mar_flag: true,
        mobiliado_flag: true
      ).tap { |habitation| habitation.address.update!(cidade: "Balneário Camboriú", bairro: "Centro") }
      create(
        :habitation,
        codigo: "9153",
        categoria: "Apartamento",
        valor_venda_cents: 1_000_000_00,
        valor_locacao_cents: 0,
        vista_frente_mar_flag: true,
        mobiliado_flag: true
      ).tap { |habitation| habitation.address.update!(cidade: "Blumenau", bairro: "Centro") }

      get "/imoveis/venda/apartamento/centro-balneario-camboriu/frente-mar+mobiliado",
          params: { format: :json }

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching.codigo)
      expect(codes).not_to include("9152", "9153")

      get habitations_path(
        category: ["Apartamento"],
        city: ["Centro - Balneário Camboriú"],
        transaction_type: "venda",
        characteristics: ["frente_mar", "mobiliado"],
        format: :json
      )

      expect(response).to have_http_status(:ok)
      legacy_codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(legacy_codes).to include(matching.codigo)
    end

    it "accepts legacy home search param names" do
      matching = create(
        :habitation,
        codigo: "9201",
        categoria: "Apartamento",
        cidade: "Balneário Camboriú",
        bairro: "Centro",
        valor_venda_cents: 1_000_000_00,
        valor_locacao_cents: 0
      )
      create(
        :habitation,
        codigo: "9202",
        categoria: "Apartamento",
        cidade: "Balneário Camboriú",
        bairro: "Centro",
        valor_venda_cents: 0,
        valor_locacao_cents: 4_000_00
      )

      get habitations_path(
        finalidade: "Venda",
        tipo: "Apartamento",
        cidade: "Centro - Balneário Camboriú",
        format: :json
      )

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching.codigo)
      expect(codes).not_to include("9202")
    end

    it "filters by fixed price ranges" do
      matching = create(:habitation, codigo: "9301", valor_venda_cents: 1_500_000_00)
      create(:habitation, codigo: "9302", valor_venda_cents: 3_500_000_00)

      get habitations_path(price_range: "1000000-2000000", transaction_type: "venda", format: :json)

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching.codigo)
      expect(codes).not_to include("9302")
    end

    it "accepts indexed category params from crawlers without breaking seo metadata" do
      matching = create(:habitation, codigo: "9303", categoria: "Casa em Condomínio", valor_venda_cents: 1_500_000_00)

      get habitations_path(transaction_type: "venda", category: { "0" => "Casa em Condomínio" }, format: :json)

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching.codigo)
    end

    it "ignores malformed price ranges before building the public query" do
      matching = create(:habitation, codigo: "9304", categoria: "Diferenciado", valor_venda_cents: 2_500_000_00)

      get habitations_path(
        category: "Diferenciado",
        city: "Balneário Camboriú",
        price_range: "2000000-3000000%' AND EXTRACTVALUE(4130,CONCAT(0x7e,1,0x7e))-- -",
        format: :json
      )

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching.codigo)
    end

    it "rejects invalid public listing pages before rendering the listing" do
      get habitations_path(page: "crawler", format: :json)

      expect(response).to have_http_status(:not_found)
    end

    it "rejects public listing pages beyond the configured hard limit" do
      get habitations_path(page: 51, format: :json)

      expect(response).to have_http_status(:not_found)
    end

    it "rejects public listing pages beyond the available result set" do
      create(:habitation, codigo: "PAGE-1")

      get habitations_path(page: 2, format: :json)

      expect(response).to have_http_status(:not_found)
    end

    it "filters rent by rental price ranges" do
      matching = create(:habitation, codigo: "9401", status: "Aluguel", valor_venda_cents: 0, valor_locacao_cents: 7_500_00)
      create(:habitation, codigo: "9402", status: "Aluguel", valor_venda_cents: 0, valor_locacao_cents: 18_000_00)
      create(
        :habitation,
        codigo: "9403",
        status: "Aluguel",
        valor_venda_cents: 0,
        valor_locacao_cents: 4_000_00,
        valor_condominio_cents: 3_000_00,
        valor_iptu_cents: 1_000_00,
        valor_total_aluguel_cents: 8_000_00
      )

      get habitations_path(price_range: "5000-10000", transaction_type: "aluguel", format: :json)

      expect(response).to have_http_status(:ok)
      codes = JSON.parse(response.body).map { |item| item.fetch("codigo") }
      expect(codes).to include(matching.codigo)
      expect(codes).not_to include("9402")
      expect(codes).not_to include("9403")
    end
  end

  describe "GET /imoveis/autocomplete" do
    it "retorna código de imóvel público com URL direta" do
      habitation = create(
        :habitation,
        codigo: "AUTO-COD-123",
        slug: "apartamento-auto-cod-123",
        titulo_anuncio: "Apartamento com vista para o mar"
      )

      get autocomplete_habitations_path(q: "AUTO-COD")

      expect(response).to have_http_status(:ok)
      item = JSON.parse(response.body).find { |entry| entry.fetch("type") == "codigo" }
      expect(item).to include(
        "label" => "AUTO-COD-123 - Apartamento com vista para o mar",
        "value" => habitation.codigo,
        "type" => "codigo",
        "url" => habitation_path(habitation)
      )
    end

    it "retorna empreendimento público com URL direta" do
      development = create(
        :habitation,
        codigo: "DEV-YACHT-123",
        tipo: "Empreendimento",
        nome_empreendimento: "Yachthouse By Pininfarina",
        slug: "yachthouse-by-pininfarina",
        valor_venda_cents: 0,
        pictures: [],
        fotos_empreendimento: [{ "url" => public_photo_url("development-yacht.jpg") }]
      )
      create(
        :habitation,
        codigo: "UNIT-YACHT-123",
        codigo_empreendimento: development.codigo,
        nome_empreendimento: development.nome_empreendimento,
        valor_venda_cents: 1_500_000_00
      )

      get autocomplete_habitations_path(q: "Yach")

      expect(response).to have_http_status(:ok)
      item = JSON.parse(response.body).find { |entry| entry.fetch("type") == "empreendimento" }
      expect(item).to include(
        "label" => "Yachthouse By Pininfarina (Empreendimento)",
        "value" => development.nome_empreendimento,
        "type" => "empreendimento",
        "url" => empreendimento_details_path(development)
      )
    end
  end
end
