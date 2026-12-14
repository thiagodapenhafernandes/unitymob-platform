require "rails_helper"
require "tempfile"

RSpec.describe "Admin::HabitationMedia", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  let(:admin) { create(:admin_user, :admin, email: "media-admin-#{SecureRandom.hex(8)}@salute.test") }

  def unique_media_code
    "9#{SecureRandom.random_number(10**11).to_s.rjust(11, '0')}"
  end

  def create_media_habitation(**attrs)
    token = SecureRandom.hex(6)
    create(
      :habitation,
      {
        codigo: unique_media_code,
        endereco: "Rua Media #{token}",
        numero: token.to_i(16).to_s
      }.merge(attrs)
    )
  end

  before do
    host! "localhost"
    allow(Storage::PublicPropertyPhoto).to receive(:public_base_url).and_return("https://cdn.saluteimoveis.com.br")
    allow_any_instance_of(HabitationDuplicateChecker).to receive(:call).and_return(
      HabitationDuplicateChecker::Result.new(complete: false, matches: [], comparison: :street)
    )
    allow_any_instance_of(Admin::HabitationMediaController).to receive(:verify_authenticity_token)
    sign_in admin
  end

  it "renderiza o conteúdo do modal de mídia com o mesmo manager do módulo" do
    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto um"), filename: "um.jpg", content_type: "image/jpeg")
    habitation.photos.attach(io: StringIO.new("foto dois"), filename: "dois.jpg", content_type: "image/jpeg")

    get modal_admin_habitation_media_path(habitation), headers: { "X-Requested-With" => "XMLHttpRequest" }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("ax-media-modal__header--compact")
    expect(response.body).to include("ax-media-manager--compact")
    expect(response.body).to include("Configurações de mídia")
    expect(response.body).to include("photo-upload")
    expect(response.body).to include("draggable-item")
    expect(response.body).to include("media-photo-drag-handle")
    expect(response.body).to include("ax-media-ambiente-select")
    expect(response.body).to include("1 Quarto")
    expect(response.body).to include("5 Banheiros")
    expect(response.body).not_to include("Configurar ambiente")
    Habitation::FOTO_CLASSIFICACAO.each do |classification|
      expect(response.body).to include(%(value="#{classification}"))
    end
    expect(response.body).to include("data-photo-upload-async-submit=\"true\"")
    expect(response.body).to include("ax-media-modal__footer-feedback")
    expect(response.body).to include("data-photo-upload-feedback")
    expect(response.body).to include(upload_admin_habitation_media_path(habitation, format: :json))
    expect(response.body).to include(download_admin_habitation_media_path(habitation))
  end

  it "usa o cabeçalho compacto de detalhe e o campo compartilhado de Shorts" do
    habitation = create_media_habitation
    get admin_habitation_media_path(habitation)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("ax-mobile-detail-header", "Mídia do imóvel", "habitation_short_video_url")
  end

  it "salva e limpa Shorts sem substituir vídeos completos ou tour" do
    habitation = create_media_habitation(videos: ["https://youtu.be/dQw4w9WgXcQ"], tour_virtual: "https://tour.example.com")
    patch admin_habitation_media_path(habitation, format: :json), params: { habitation: { short_video_url: "https://www.youtube.com/shorts/_2SaTVBZn0o" } }
    expect(response).to have_http_status(:ok)
    expect(habitation.reload.short_video_url).to include("/shorts/")
    expect(habitation.videos).to eq(["https://youtu.be/dQw4w9WgXcQ"])
    expect(habitation.tour_virtual).to eq("https://tour.example.com")
    patch admin_habitation_media_path(habitation, format: :json), params: { habitation: { short_video_url: "" } }
    expect(response).to have_http_status(:ok)
    expect(habitation.reload.short_video_url).to be_nil
  end

  it "retorna erro de validação sem salvar um Shorts inválido" do
    habitation = create_media_habitation
    patch admin_habitation_media_path(habitation, format: :json), params: { habitation: { short_video_url: "javascript:alert(1)" } }
    expect(response).to have_http_status(:unprocessable_entity)
    expect(habitation.reload.short_video_url).to be_nil
  end

  it "não altera Shorts de outra conta" do
    other = Tenant.create!(name: "Outra mídia", slug: "media-other-#{SecureRandom.hex(5)}")
    habitation = create_media_habitation(tenant: other)
    patch admin_habitation_media_path(habitation, format: :json), params: { habitation: { short_video_url: "https://cdn.example.com/reel.mp4" } }
    expect(response).to have_http_status(:not_found)
    expect(habitation.reload.short_video_url).to be_nil
  end

  it "baixa fotos selecionadas em um arquivo zip" do
    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto um"), filename: "um.jpg", content_type: "image/jpeg")
    habitation.photos.attach(io: StringIO.new("foto dois"), filename: "dois.jpg", content_type: "image/jpeg")
    attachment_ids = habitation.photos.attachments.order(:id).pluck(:id)

    post download_admin_habitation_media_path(habitation), params: {
      habitation: {
        photo_ids: attachment_ids
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/zip")
    expect(response.headers["Content-Disposition"]).to include("attachment")
    expect(response.headers["Content-Disposition"]).to include("fotos-imovel-#{habitation.codigo}")
    expect(response.body.bytes.first(2).pack("C*")).to eq("PK")
    expect(response.body).to include("#{habitation.codigo}-01.jpg")
    expect(response.body).to include("#{habitation.codigo}-02.jpg")
  end

  it "remove fotos selecionadas em lote e registra auditoria" do
    habitation = create_media_habitation(
      imovel_dwv: "Sim",
      pictures: [
        { "url" => "https://cdn.saluteimoveis.com.br/externa-um.jpg" },
        { "url" => "https://cdn.saluteimoveis.com.br/externa-dois.jpg" }
      ]
    )
    habitation.photos.attach(io: StringIO.new("foto um"), filename: "um.jpg", content_type: "image/jpeg")
    habitation.photos.attach(io: StringIO.new("foto dois"), filename: "dois.jpg", content_type: "image/jpeg")
    attachments = habitation.photos.attachments.order(:id).to_a

    expect {
      delete destroy_selected_admin_habitation_media_path(habitation, format: :json), params: {
        habitation: {
          photo_ids: [attachments.first.id],
          picture_indices: ["1"]
        }
      }
    }.to change(HabitationAuditLog, :count).by(2)

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)
    habitation.reload

    expect(habitation.photos.attachments.map(&:id)).to contain_exactly(attachments.second.id)
    expect(habitation.pictures).to eq([{ "url" => "https://cdn.saluteimoveis.com.br/externa-um.jpg" }])
    expect(payload["gallery_html"]).not_to include(%(data-id="#{attachments.first.id}"))
    expect(payload["gallery_html"]).to include(%(data-id="#{attachments.second.id}"))
    expect(HabitationAuditLog.where(habitation: habitation, action: "attachments_changed").count).to eq(2)
  end

  it "baixa fotos herdadas do empreendimento no mesmo fluxo de zip" do
    development = create_media_habitation(
      codigo: "DEV-DOWNLOAD-#{SecureRandom.hex(6)}",
      tipo: "Empreendimento",
      pictures: [{ "url" => "https://cdn.saluteimoveis.com.br/serenity-externa.jpg" }]
    )
    unit = create_media_habitation(
      codigo_empreendimento: development.codigo,
      use_development_photos_flag: true,
      pictures: []
    )
    allow_any_instance_of(Admin::HabitationMediaController)
      .to receive(:download_external_picture)
      .and_return("foto empreendimento")

    post download_admin_habitation_media_path(unit), params: {
      habitation: {
        development_indices: ["0"]
      }
    }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/zip")
    expect(response.body.bytes.first(2).pack("C*")).to eq("PK")
    expect(response.body).to include("#{unit.codigo}-01.jpg")
    expect(response.body).to include("foto empreendimento")
  end

  it "salva mídia por JSON e devolve payload para manter o modal na tela" do
    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto existente"), filename: "existente.jpg", content_type: "image/jpeg")
    attachment = habitation.photos.attachments.first

    patch admin_habitation_media_path(habitation), params: {
      habitation: {
        foto_classificacao: "Boas",
        ordered_photo_ids: attachment.id.to_s,
        tour_virtual: "https://example.com/tour-360",
        videos: ["https://example.com/video"]
      }
    }, headers: { "Accept" => "application/json", "X-Requested-With" => "XMLHttpRequest" }

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)
    habitation.reload

    expect(payload["ok"]).to eq(true)
    expect(payload["gallery_html"]).to include("attached-photo-item")
    expect(payload.dig("counts", "photos")).to eq(1)
    expect(payload.dig("inputs", "ordered_photo_ids")).to eq(attachment.id.to_s)
    expect(habitation.tour_virtual).to eq("https://example.com/tour-360")
  end

  it "aceita os parâmetros operacionais enviados pelo modal de mídia sem warning de strong params" do
    previous_action = ActionController::Parameters.action_on_unpermitted_parameters
    ActionController::Parameters.action_on_unpermitted_parameters = :raise

    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto removivel"), filename: "removivel.jpg", content_type: "image/jpeg")
    attachment = habitation.photos.attachments.first

    patch admin_habitation_media_path(habitation), params: {
      habitation: {
        foto_classificacao: "",
        apply_photo_watermark: "1",
        photos: [""],
        ordered_photo_ids: attachment.id.to_s,
        ordered_picture_indices: "",
        site_hidden_photo_ids: "",
        site_hidden_picture_urls: "",
        remove_photo_ids: attachment.id.to_s,
        remove_picture_indices: "",
        tour_virtual: "",
        podcast_url: ""
      }
    }, headers: { "Accept" => "application/json", "X-Requested-With" => "XMLHttpRequest" }

    expect(response).to have_http_status(:ok)
    expect(habitation.reload.photos.attachments).to be_empty
  ensure
    ActionController::Parameters.action_on_unpermitted_parameters = previous_action
  end

  it "expõe o gatilho do modal dentro da aba de mídia da edição" do
    habitation = create_media_habitation

    get edit_admin_habitation_path(habitation, anchor: "media")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Abrir organizador de mídia")
    expect(response.body).to include(modal_admin_habitation_media_path(habitation))
  end

  it "expõe o gatilho do modal no menu de ações do catálogo" do
    habitation = create_media_habitation(codigo: "99999001")

    get admin_habitations_path(ownership: "all")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Mídia e uploads")
    expect(response.body).to include(modal_admin_habitation_media_path(habitation))
    expect(response.body).to include('class="ax-menu__header admin-property-menu__header"')
    expect(response.body).to include('class="ax-menu__item admin-property-menu__item"')
  end

  it "recusa vídeo no campo de fotos com mensagem explícita" do
    habitation = create_media_habitation
    video = Tempfile.new(["media-upload", ".mp4"])
    video.write("video")
    video.rewind
    post upload_admin_habitation_media_path(habitation, format: :json), params: {
      habitation: { photos: [Rack::Test::UploadedFile.new(video.path, "video/mp4")] }
    }
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include("Envie apenas imagens")
    expect(habitation.reload.photos).not_to be_attached
    expect(habitation.watermark_photos).not_to be_attached
  ensure
    video&.close!
  end

  it "envia foto por JSON e devolve a galeria renderizada sem depender do submit do cadastro" do
    habitation = create_media_habitation
    uploaded_photo = Tempfile.new(["media-upload", ".jpg"])
    uploaded_photo.write("foto nova")
    uploaded_photo.rewind
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_attachment).and_return("https://cdn.example.test/media-upload.jpg")
    allow(Storage::PublicPropertyPhoto).to receive(:publish_attachment!).and_return(true)

    post upload_admin_habitation_media_path(habitation, format: :json), params: {
      habitation: {
        photos: [Rack::Test::UploadedFile.new(uploaded_photo.path, "image/jpeg")]
      }
    }

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)
    habitation.reload

    expect(payload["ok"]).to eq(true)
    expect(payload["gallery_html"]).to include("attached-photo-item")
    expect(payload.dig("counts", "photos")).to eq(1)
    expect(payload.dig("inputs", "ordered_photo_ids")).to eq(habitation.photos.attachments.first.id.to_s)
    expect(habitation.photos.attachments.size).to eq(1)
    expect(Storage::PublicPropertyPhoto).to have_received(:publish_attachment!).with(instance_of(ActiveStorage::Attachment))
  ensure
    uploaded_photo&.close
    uploaded_photo&.unlink
  end

  it "agenda marca d'água no upload assíncrono quando o seletor está ativo" do
    habitation = create_media_habitation
    setting = PropertySetting.instance(tenant: habitation.tenant)
    setting.watermark_image.attach(io: StringIO.new(File.binread(Rails.root.join("spec/fixtures/files/watermark.png"))), filename: "watermark.png", content_type: "image/png")
    uploaded_photo = Tempfile.new(["media-upload-watermark", ".jpg"])
    uploaded_photo.write("foto nova")
    uploaded_photo.rewind
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_attachment).and_return("https://cdn.example.test/media-upload-watermark.jpg")
    allow(Storage::PublicPropertyPhoto).to receive(:publish_attachment!).and_return(true)
    expect(HabitationPhotoWatermarkJob).to receive(:perform_later) do |habitation_id, attachment_ids, setting_id, tenant_id:|
      expect(habitation_id).to eq(habitation.id)
      expect(attachment_ids).to all(be_a(Integer))
      expect(setting_id).to eq(setting.id)
      expect(tenant_id).to eq(habitation.tenant_id)
    end

    post upload_admin_habitation_media_path(habitation, format: :json), params: {
      habitation: {
        apply_photo_watermark: "1",
        photos: [Rack::Test::UploadedFile.new(uploaded_photo.path, "image/jpeg")]
      }
    }

    expect(response).to have_http_status(:ok)
  ensure
    uploaded_photo&.close
    uploaded_photo&.unlink
  end

  it "reordena fotos por JSON e devolve hidden fields consistentes" do
    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto um"), filename: "um.jpg", content_type: "image/jpeg")
    habitation.photos.attach(io: StringIO.new("foto dois"), filename: "dois.jpg", content_type: "image/jpeg")
    attachments = habitation.photos.attachments.order(:id).to_a

    patch reorder_admin_habitation_media_path(habitation, format: :json), params: {
      habitation: {
        ordered_photo_ids: attachments.reverse.map(&:id).join(",")
      }
    }

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)

    expect(payload["gallery_html"]).to include(%(data-id="#{attachments.second.id}"))
    expect(payload.dig("inputs", "ordered_photo_ids")).to eq(attachments.reverse.map(&:id).join(","))
    expect(habitation.reload.photo_ids_order).to eq(attachments.reverse.map(&:id))
  end

  it "reordena fotos DWV duas vezes com os índices da galeria atualizada" do
    habitation = create_media_habitation(imovel_dwv: "Sim", pictures: %w[a b c].map { |name| { "url" => "https://dwvimagesv1.b-cdn.net/#{name}.jpg" } })
    ["2,0,1", "1,0,2"].each do |order|
      patch reorder_admin_habitation_media_path(habitation, format: :json), params: { habitation: { ordered_picture_indices: order } }
      expect(response).to have_http_status(:ok)
      payload = JSON.parse(response.body)
      expect(payload.dig("inputs", "ordered_picture_indices")).to eq("0,1,2")
      expect(payload["gallery_html"]).to include('data-api-index="0"')
    end
    expect(habitation.reload.pictures.map { |pic| File.basename(pic["url"]) }).to eq(%w[a.jpg c.jpg b.jpg])
  end

  it "atualiza visibilidade de fotos e imagens da API por JSON" do
    habitation = create_media_habitation(
      imovel_dwv: "Sim",
      pictures: [
        { "url" => "https://example.com/site.jpg" },
        { "url" => "https://example.com/interna.jpg" }
      ]
    )
    habitation.photos.attach(io: StringIO.new("foto local"), filename: "foto-local.jpg", content_type: "image/jpeg")
    attachment = habitation.photos.attachments.first

    patch visibility_admin_habitation_media_path(habitation, format: :json), params: {
      habitation: {
        site_hidden_photo_ids: attachment.id.to_s,
        site_hidden_picture_urls: "https://example.com/interna.jpg"
      }
    }

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)
    habitation.reload
    gallery = Nokogiri::HTML.fragment(payload.fetch("gallery_html"))
    attached_visibility_button = gallery.at_css(%([data-photo-id="#{attachment.id}"]))

    expect(payload.dig("inputs", "site_hidden_photo_ids")).to eq(attachment.id.to_s)
    expect(payload.dig("inputs", "site_hidden_picture_urls")).to eq("https://example.com/interna.jpg")
    expect(habitation.site_hidden_photo_ids).to contain_exactly(attachment.id)
    expect(habitation.pictures.second["site_hidden"]).to eq(true)
    expect(attached_visibility_button["aria-pressed"]).to eq("false")
    expect(attached_visibility_button.at_css("span")).to be_nil
  end

  it "expõe no modal o botão e a rota assíncrona de visibilidade" do
    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto local"), filename: "foto-local.jpg", content_type: "image/jpeg")

    get modal_admin_habitation_media_path(habitation), headers: { "X-Requested-With" => "XMLHttpRequest" }

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML.fragment(response.body)
    visibility_button = html.at_css('[data-action*="photo-upload#toggleSiteVisibility"]')
    expect(visibility_button).to be_present
    expect(response.body).to include("data-photo-upload-visibility-url-value")
    expect(visibility_button["aria-label"]).to eq("Foto publicada no site")
    expect(visibility_button["aria-pressed"]).to eq("true")
    expect(visibility_button.at_css("i.bi-globe2[aria-hidden='true']")).to be_present
    expect(visibility_button.at_css("span")).to be_nil
  end

  it "renderiza seleção de ambiente para imagem externa da API no modal" do
    # Imagens de DWV ficam na URL própria do DWV (não baixamos para o nosso
    # Spaces), então usam URL externa e não passam pelo resolver de CDN.
    habitation = create_media_habitation(
      imovel_dwv: "Sim",
      pictures: [
        { "url" => "https://dwvapp.com.br/fotos/cozinha.jpg" },
        { "url" => "https://dwvapp.com.br/fotos/quarto.jpg" }
      ]
    )

    get modal_admin_habitation_media_path(habitation), headers: { "X-Requested-With" => "XMLHttpRequest" }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("api-picture-item")
    expect(response.body).to include("data-media-tools-picture-index-param=\"0\"")
    expect(response.body).to include("ax-media-ambiente-select")
    expect(response.body).to include("5 Banheiros")
  end

  it "exibe fotos do empreendimento vinculado no modal da unidade" do
    development = create_media_habitation(
      codigo: "DEV-MODAL-#{SecureRandom.hex(6)}",
      tipo: "Empreendimento",
      pictures: [{ "url" => "https://cdn.saluteimoveis.com.br/serenity-externa.jpg" }]
    )
    unit = create_media_habitation(
      codigo_empreendimento: development.codigo,
      use_development_photos_flag: true,
      pictures: []
    )
    unit.photos.attach(io: StringIO.new("foto unidade"), filename: "unidade.jpg", content_type: "image/jpeg")

    get modal_admin_habitation_media_path(unit), headers: { "X-Requested-With" => "XMLHttpRequest" }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("https://cdn.saluteimoveis.com.br/serenity-externa.jpg")
    expect(response.body).to include("Foto herdada do empreendimento")
    expect(response.body).to include("data-media-tools-development-index-param=\"0\"")
    expect(response.body).to include("2 itens vinculados")
  end

  it "remove foto anexada por JSON e devolve a galeria atualizada" do
    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto um"), filename: "um.jpg", content_type: "image/jpeg")
    habitation.photos.attach(io: StringIO.new("foto dois"), filename: "dois.jpg", content_type: "image/jpeg")
    attachments = habitation.photos.attachments.order(:id).to_a

    delete destroy_photo_admin_habitation_media_path(habitation, format: :json), params: {
      photo_id: attachments.first.id
    }

    expect(response).to have_http_status(:ok)
    payload = JSON.parse(response.body)
    habitation.reload

    expect(payload["gallery_html"]).not_to include(%(data-id="#{attachments.first.id}"))
    expect(payload["gallery_html"]).to include(%(data-id="#{attachments.second.id}"))
    expect(habitation.photos.attachments.map(&:id)).to contain_exactly(attachments.second.id)
  end

  it "salva ambiente da foto por JSON" do
    habitation = create_media_habitation
    habitation.photos.attach(io: StringIO.new("foto quarto"), filename: "quarto.jpg", content_type: "image/jpeg")
    attachment = habitation.photos.attachments.first

    patch ambiente_admin_habitation_media_path(habitation, format: :json), params: {
      habitation: {
        photo_id: attachment.id,
        ambiente: "2 Quartos"
      }
    }

    expect(response).to have_http_status(:ok)
    metadata = attachment.blob.reload.metadata
    payload = JSON.parse(response.body)

    expect(metadata["ambiente"]).to eq("2 Quartos")
    expect(metadata).not_to have_key("ambiente_position")
    expect(payload["gallery_html"]).to include("2 Quartos")
  end

  context "quando o usuário é corretor" do
    let(:admin) { create(:admin_user, email: "media-broker-#{SecureRandom.hex(8)}@salute.test") }

    # O perfil "agent" do tenant de teste vem sem permissões; a factory não o
    # atualiza. Garante as permissões padrão de Corretor (imoveis view/media,
    # escopo own) para o corretor conseguir acessar o catálogo/mídia.
    before { admin.profile.update!(permissions: Profile.default_permissions_for("Corretor")) }

    it "mantém o Shorts bloqueado quando a permissão de vídeos está travada" do
      permissions = admin.profile.permissions.deep_dup
      permissions["imoveis"]["locked_fields"] = ["videos"]
      admin.profile.update!(permissions: permissions)
      habitation = create_media_habitation
      patch admin_habitation_media_path(habitation, format: :json), params: { habitation: { short_video_url: "https://cdn.example.com/reel.mp4" } }
      expect(response).to have_http_status(:ok)
      expect(habitation.reload.short_video_url).to be_nil
    end

    it "exibe Mídia e uploads no menu do catálogo para imóveis visíveis" do
      habitation = create_media_habitation(codigo: "99999002")

      get admin_habitations_path(ownership: "all")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Mídia e uploads")
      expect(response.body).to include(modal_admin_habitation_media_path(habitation))
    end

    it "permite abrir o modal de mídia de imóvel visível no catálogo" do
      habitation = create_media_habitation

      get modal_admin_habitation_media_path(habitation), headers: { "X-Requested-With" => "XMLHttpRequest" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("ax-media-modal__header--compact")
      expect(response.body).to include(upload_admin_habitation_media_path(habitation, format: :json))
    end

    it "permite enviar foto em imóvel visível sem liberar edição completa do cadastro" do
      habitation = create_media_habitation
      uploaded_photo = Tempfile.new(["media-broker-upload", ".jpg"])
      uploaded_photo.write("foto corretor")
      uploaded_photo.rewind

      post upload_admin_habitation_media_path(habitation, format: :json), params: {
        habitation: {
          photos: [Rack::Test::UploadedFile.new(uploaded_photo.path, "image/jpeg")]
        }
      }

      expect(response).to have_http_status(:ok)
      expect(habitation.reload.photos.attachments.size).to eq(1)
    ensure
      uploaded_photo&.close
      uploaded_photo&.unlink
    end

    it "impede abrir o organizador quando a ação está travada no perfil" do
      permissions = Profile.default_permissions_for("Corretor").deep_dup
      permissions["imoveis"]["locked_fields"] = ["acao:abrir_organizador_midia"]
      admin.profile.update!(permissions: permissions)
      habitation = create_media_habitation

      get modal_admin_habitation_media_path(habitation), headers: { "X-Requested-With" => "XMLHttpRequest" }

      expect(response).to redirect_to(admin_habitations_path)
    end

    it "impede remover foto quando a ação está travada no perfil" do
      permissions = Profile.default_permissions_for("Corretor").deep_dup
      permissions["imoveis"]["locked_fields"] = ["acao:remover_foto"]
      admin.profile.update!(permissions: permissions)
      habitation = create_media_habitation(admin_user: admin)
      habitation.photos.attach(io: StringIO.new("foto protegida"), filename: "protegida.jpg", content_type: "image/jpeg")

      delete destroy_photo_admin_habitation_media_path(habitation, format: :json), params: {
        photo_id: habitation.photos.attachments.first.id
      }

      expect(response).to have_http_status(:forbidden)
      expect(habitation.reload.photos.attachments.size).to eq(1)
    end

    it "mantém bloqueada a mídia de captação rascunho de outro corretor" do
      habitation = create_media_habitation(intake_origin: Habitation::INTAKE_ORIGIN_BROKER, intake_status: "draft", exibir_no_site_flag: false)

      get modal_admin_habitation_media_path(habitation), headers: { "X-Requested-With" => "XMLHttpRequest" }

      expect(response).to redirect_to(admin_habitations_path)
    end

    it "não exibe nem abre mídia quando o perfil desmarca a permissão" do
      admin.profile.update!(
        permissions: Profile.default_permissions_for("Corretor").deep_merge(
          "imoveis" => { "media" => false }
        )
      )
      habitation = create_media_habitation(codigo: "99999003")

      get admin_habitations_path(ownership: "all")

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(modal_admin_habitation_media_path(habitation))

      get modal_admin_habitation_media_path(habitation), headers: { "X-Requested-With" => "XMLHttpRequest" }

      expect(response).to redirect_to(admin_habitations_path)
    end
  end
  it "mostra o processamento sem expor a URL da foto original" do
    habitation = create_media_habitation
    habitation.watermark_photos.attach(io: StringIO.new("foto"), filename: "pendente.jpg", content_type: "image/jpeg")
    get watermark_status_admin_habitation_media_path(habitation, format: :json)
    expect(response).to have_http_status(:ok)
    payload = response.parsed_body
    expect(payload.fetch("photos")).to be_empty
    expect(payload.fetch("watermark_photos").first["filename"]).to eq("pendente.jpg")
    expect(payload.fetch("watermark_html")).to include("Na fila de processamento")
    expect(payload.fetch("gallery_html")).to include("watermark_preview")
    expect(payload.fetch("gallery_html")).not_to include("/rails/active_storage/")
  end

  it "retoma uma falha e remove somente a pendência selecionada" do
    habitation = create_media_habitation
    habitation.watermark_photos.attach(io: StringIO.new("foto"), filename: "pendente.jpg", content_type: "image/jpeg")
    attachment = habitation.watermark_photos.attachments.first
    attachment.blob.update!(metadata: { "watermark_status" => "failed" })
    expect {
      post retry_watermark_admin_habitation_media_path(habitation, format: :json), params: { photo_id: attachment.id }
    }.to have_enqueued_job(HabitationPhotoWatermarkJob)
    expect(response).to have_http_status(:ok)
    expect(attachment.reload.blob.metadata["watermark_status"]).to eq("pending")
    delete discard_watermark_admin_habitation_media_path(habitation, format: :json), params: { photo_id: attachment.id }
    expect(response).to have_http_status(:ok)
    expect(habitation.reload.watermark_photos).not_to be_attached
  end

  it "bloqueia a retomada quando o perfil não permite aplicar marca" do
    habitation = create_media_habitation
    habitation.watermark_photos.attach(io: StringIO.new("foto"), filename: "pendente.jpg", content_type: "image/jpeg")
    attachment = habitation.watermark_photos.attachments.first
    attachment.blob.update!(metadata: { "watermark_status" => "failed" })
    allow_any_instance_of(Habitations::FieldLockPolicy).to receive(:field_locked?).and_call_original
    allow_any_instance_of(Habitations::FieldLockPolicy).to receive(:field_locked?).with("apply_photo_watermark").and_return(true)
    expect {
      post retry_watermark_admin_habitation_media_path(habitation, format: :json), params: { photo_id: attachment.id }
    }.not_to have_enqueued_job(HabitationPhotoWatermarkJob)
    expect(response).to have_http_status(:forbidden)
  end

  it "não aceita uma pendência de outro imóvel" do
    habitation = create_media_habitation
    other = create_media_habitation
    other.watermark_photos.attach(io: StringIO.new("foto"), filename: "outra.jpg", content_type: "image/jpeg")
    id = other.watermark_photos.attachments.first.id
    delete discard_watermark_admin_habitation_media_path(habitation, format: :json), params: { photo_id: id }
    expect(response).to have_http_status(:not_found)
    expect(other.reload.watermark_photos).to be_attached
  end

  it "mostra a miniatura pendente apenas no imóvel correto e sem cache público" do
    habitation = create_media_habitation
    habitation.watermark_photos.attach(io: StringIO.new("imagem"), filename: "pendente.jpg", content_type: "image/jpeg")
    attachment = habitation.watermark_photos.attachments.first
    get watermark_preview_admin_habitation_media_path(habitation, photo_id: attachment.id)
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq("imagem")
    expect(response.headers["Cache-Control"]).to include("no-store")
    other = create_media_habitation
    get watermark_preview_admin_habitation_media_path(other, photo_id: attachment.id)
    expect(response).to have_http_status(:not_found)
  end

  it "não serve conteúdo ativo como miniatura pendente" do
    habitation = create_media_habitation
    habitation.watermark_photos.attach(io: StringIO.new("<svg></svg>"), filename: "foto.svg", content_type: "image/svg+xml")
    get watermark_preview_admin_habitation_media_path(habitation, photo_id: habitation.watermark_photos.attachments.first.id)
    expect(response).to have_http_status(:unsupported_media_type)
  end

end
