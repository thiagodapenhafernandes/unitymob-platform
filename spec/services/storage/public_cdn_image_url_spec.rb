require "rails_helper"

RSpec.describe Storage::PublicCdnImageUrl do
  before do
    allow(Storage::PublicPropertyPhoto).to receive(:public_base_url).and_return("https://cdn.saluteimoveis.com.br")
  end

  it "não resolve rota interna do Active Storage como URL pública" do
    source = "https://dev.unitymob.com.br/rails/active_storage/blobs/proxy/signed/foto.jpg"

    expect(described_class.resolve(source)).to be_nil
  end

  it "não resolve URL externa da Vista como fonte pública própria" do
    source = "https://cdn.vistahost.com.br/salute/foto.jpg"

    expect(described_class.resolve(source)).to be_nil
  end

  it "bloqueia URL da Vista mesmo quando alguém tenta confiar o host por ENV" do
    source = "https://cdn.vistahost.com.br/salute/foto.jpg"
    previous = ENV["TRUSTED_EXTERNAL_IMAGE_HOSTS"]

    ENV["TRUSTED_EXTERNAL_IMAGE_HOSTS"] = "cdn.vistahost.com.br"

    expect(described_class.resolve(source)).to be_nil
  ensure
    ENV["TRUSTED_EXTERNAL_IMAGE_HOSTS"] = previous
  end

  it "não aceita origem direta do Spaces como URL pública quando há CDN configurado" do
    source = "https://imob.sfo3.digitaloceanspaces.com/foto.jpg"

    expect(described_class.resolve(source)).to be_nil
  end

  it "mantém URL já servida pelo CDN configurado" do
    source = "https://cdn.saluteimoveis.com.br/foto.jpg"

    expect(described_class.resolve(source)).to eq(source)
  end

  it "normaliza barras duplicadas no início do caminho do CDN" do
    source = "https://dwvimagesv1.b-cdn.net//images/properties/foto.jpg?crop=200,300"

    expect(described_class.resolve(source)).to eq(
      "https://dwvimagesv1.b-cdn.net/images/properties/foto.jpg?crop=200,300"
    )
  end

  it "não consulta materialização local para payload que já aponta para o CDN configurado" do
    source = { "url" => "https://cdn.saluteimoveis.com.br/foto.jpg" }

    expect(VistaFileAsset).not_to receive(:where)
    expect(described_class.resolve(source)).to eq(source["url"])
  end

  it "não consulta materialização local nem resolve payload externo não confiável" do
    source = { "url" => "https://cdn.vistahost.com.br/salute/foto.jpg" }

    expect(VistaFileAsset).not_to receive(:where)
    expect(described_class.resolve(source)).to be_nil
  end

  it "resolve blob publicado para URL de CDN" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("image"),
      filename: "foto.jpg",
      content_type: "image/jpeg"
    )
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(blob).and_return("https://cdn.saluteimoveis.com.br/#{blob.key}")

    expect(described_class.resolve(blob)).to eq("https://cdn.saluteimoveis.com.br/#{blob.key}")
  end

  it "resolve anexo publicado para URL de CDN" do
    habitation = create(:habitation, codigo: "CDN-ONLY-1", address_attributes: address_attributes)
    habitation.photos.attach(
      io: StringIO.new("image"),
      filename: "foto.jpg",
      content_type: "image/jpeg"
    )
    attachment = habitation.photos.attachments.first
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_attachment).with(attachment).and_return("https://cdn.saluteimoveis.com.br/#{attachment.blob.key}")

    expect(described_class.resolve({ "attachment" => attachment })).to eq("https://cdn.saluteimoveis.com.br/#{attachment.blob.key}")
  end

  it "resolve anexo privado fora de fotos públicas pelo proxy do Active Storage" do
    setting = HomeSetting.instance
    setting.hero_background_desktop.attach(
      io: StringIO.new("image"),
      filename: "hero.jpg",
      content_type: "image/jpeg"
    )
    attachment = setting.hero_background_desktop.attachment

    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_attachment).with(attachment).and_return(nil)

    result = described_class.resolve(setting.hero_background_desktop)

    expect(result).to include("/rails/active_storage/blobs/proxy/")
    expect(result).to end_with("/hero.jpg")
  end

  it "não enfileira saver como transformação do Active Storage" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("image"),
      filename: "foto.jpg",
      content_type: "image/jpeg"
    )

    allow(blob).to receive(:variable?).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(blob).and_return("https://cdn.saluteimoveis.com.br/#{blob.key}")
    allow(Rails.cache).to receive(:write).and_return(true)
    allow(Storage::TransformVariantJob).to receive(:perform_later)

    described_class.resolve(blob, resize_to_fill: [640, 480], saver: { quality: 82 })

    expect(Storage::TransformVariantJob).to have_received(:perform_later).with(blob, resize_to_fill: [640, 480])
  end

  it "inclui formato moderno na transformação solicitada" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("image"),
      filename: "foto.jpg",
      content_type: "image/jpeg"
    )

    allow(blob).to receive(:variable?).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(blob).and_return("https://cdn.saluteimoveis.com.br/#{blob.key}")
    allow(Rails.cache).to receive(:write).and_return(true)
    allow(Storage::TransformVariantJob).to receive(:perform_later)

    described_class.resolve(blob, resize_to_fill: [640, 480], format: :webp)

    expect(Storage::TransformVariantJob).to have_received(:perform_later).with(blob, resize_to_fill: [640, 480], format: :webp)
  end

  it "não retorna rota de representação quando force_variant está ativo sem variante processada" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("image"),
      filename: "foto.jpg",
      content_type: "image/jpeg"
    )
    variant = instance_double(
      ActiveStorage::VariantWithRecord,
      blob: instance_double(ActiveStorage::Blob, signed_id: "signed-blob")
    )

    allow(blob).to receive(:variable?).and_return(true)
    allow(blob).to receive(:variant).with(resize_to_fill: [640, 480], format: :webp).and_return(variant)
    allow(variant).to receive(:respond_to?).with(:processed?, true).and_return(false)
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(blob).and_return("https://cdn.saluteimoveis.com.br/#{blob.key}")
    allow(Rails.cache).to receive(:write).and_call_original
    allow(Rails.cache).to receive(:write).with(
      described_class.transform_cache_key(blob.id, resize_to_fill: [640, 480], format: :webp),
      "1",
      unless_exist: true,
      expires_in: described_class::TRANSFORM_ENQUEUE_TTL
    ).and_return(true)
    allow(Storage::TransformVariantJob).to receive(:perform_later)

    result = described_class.resolve(
      blob,
      resize_to_fill: [640, 480],
      format: :webp,
      representation_proxy: true,
      force_variant: true
    )

    expect(result).to eq("https://cdn.saluteimoveis.com.br/#{blob.key}")
    expect(Storage::TransformVariantJob).to have_received(:perform_later).with(blob, resize_to_fill: [640, 480], format: :webp)
  end

  it "limpa variante registrada sem objeto no storage e usa a foto original como fallback" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("image"),
      filename: "foto.jpg",
      content_type: "image/jpeg"
    )
    variant_blob = instance_double(
      ActiveStorage::Blob,
      id: 456,
      key: "missing-variant-key",
      service_name: blob.service_name,
      service: instance_double(ActiveStorage::Service, exist?: false),
      metadata: {},
      reload: true,
      attachments: double("attachments", exists?: false),
      destroy: true
    )
    image = instance_double(ActiveStorage::Attachment, blob: variant_blob, delete: true)
    variation = instance_double(ActiveStorage::Variation, digest: "digest", key: "signed-variation")
    variant = instance_double(
      ActiveStorage::VariantWithRecord,
      blob: blob,
      image: image,
      variation: variation,
      filename: ActiveStorage::Filename.new("foto.webp")
    )
    variant_record = instance_double(ActiveStorage::VariantRecord, id: 789, image: image, destroy: true)

    allow(blob).to receive(:variable?).and_return(true)
    allow(blob).to receive(:variant).with(resize_to_fill: [640, 480], format: :webp).and_return(variant)
    allow(variant).to receive(:respond_to?) do |method_name, *_args|
      method_name.in?([:processed?, :image])
    end
    allow(variant).to receive(:send).with(:processed?).and_return(true)
    allow(ActiveStorage::VariantRecord).to receive(:find_by).with(blob_id: blob.id, variation_digest: "digest").and_return(variant_record)
    allow(Storage::BlobAuditRecorder).to receive(:record!)
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(blob).and_return("https://cdn.saluteimoveis.com.br/#{blob.key}")
    allow(Rails.cache).to receive(:read).and_return(nil)
    allow(Rails.cache).to receive(:write).and_return(true)
    allow(Rails.cache).to receive(:delete)
    allow(Storage::TransformVariantJob).to receive(:perform_later)

    result = described_class.resolve(blob, resize_to_fill: [640, 480], format: :webp)

    expect(result).to eq("https://cdn.saluteimoveis.com.br/#{blob.key}")
    expect(variant_blob.service).not_to have_received(:exist?)
    expect(Storage::BlobAuditRecorder).not_to have_received(:record!)
    described_class.new(blob).verify_variant(variant)
    expect(Storage::BlobAuditRecorder).to have_received(:record!).with(
      blob: variant_blob,
      action: "missing_variant_cleaned",
      source: "public_cdn_image_url",
      attachment: image,
      metadata: {
        original_blob_id: blob.id,
        variant_record_id: 789,
        variation_digest: "digest",
        missing_key: "missing-variant-key"
      }
    )
    expect(image).to have_received(:delete)
    expect(variant_record).to have_received(:destroy)
    expect(variant_blob).to have_received(:destroy)
    expect(Storage::TransformVariantJob).to have_received(:perform_later).with(blob, resize_to_fill: [640, 480], format: :webp)
  end

  it "não reenfileira variante temporariamente bloqueada por falha de integridade" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("image"),
      filename: "foto-corrompida.jpg",
      content_type: "image/jpeg"
    )
    transformations = { resize_to_fill: [640, 480] }
    digest = described_class.transform_digest(resize_to_limit: [100, 100])
    blob.update!(metadata: blob.metadata.merge(
      described_class::TRANSFORM_FAILURE_METADATA_KEY => {
        digest => { "error" => "ActiveStorage::IntegrityError" }
      }
    ))

    allow(blob).to receive(:variable?).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(blob).and_return("https://cdn.saluteimoveis.com.br/#{blob.key}")
    allow(Storage::TransformVariantJob).to receive(:perform_later)

    expect(described_class.resolve(blob, **transformations)).to eq("https://cdn.saluteimoveis.com.br/#{blob.key}")
    expect(Storage::TransformVariantJob).not_to have_received(:perform_later)
  end

  it "preserva variantes já disponíveis mesmo com falha de integridade do original" do
    blob = instance_double(ActiveStorage::Blob,
      metadata: { "public_integrity_failure" => { "error" => "ActiveStorage::IntegrityError" } },
      variable?: true)
    variant_blob = instance_double(ActiveStorage::Blob, metadata: { "public_web_image" => true })
    variant = double(image: double(blob: variant_blob))
    allow(blob).to receive(:variant).and_return(variant)
    resolver = described_class.new(blob, resize_to_fill: [640, 480])
    allow(resolver).to receive(:variant_processed?).with(variant).and_return(true)
    allow(resolver).to receive(:variant_blob_exists?).with(variant).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(variant_blob, tenant: Current.tenant).and_return("https://cdn.saluteimoveis.com.br/variant.webp")
    expect(Storage::TransformVariantJob).not_to receive(:perform_later)

    expect(resolver.send(:variant_url_for, blob)).to eq("https://cdn.saluteimoveis.com.br/variant.webp")
  end

  it "persiste a quarentena no metadata compartilhado do blob" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("image"),
      filename: "foto-integridade.jpg",
      content_type: "image/jpeg"
    )
    transformations = { resize_to_fill: [640, 480] }

    described_class.mark_transform_failed(
      blob: blob,
      transformations: transformations,
      error: ActiveStorage::IntegrityError.new
    )

    digest = described_class.transform_digest(transformations)
    failure = blob.reload.metadata.dig(described_class::TRANSFORM_FAILURE_METADATA_KEY, digest)
    expect(failure).to include("error" => "ActiveStorage::IntegrityError")
    expect(failure.fetch("recorded_at")).to be_present
    expect(blob.metadata["public_integrity_failure"]).to eq(failure)
    blob.update!(metadata: blob.metadata.except(described_class::TRANSFORM_FAILURE_METADATA_KEY))
    expect(described_class.integrity_failed?(blob)).to be(true)
  end

  it "gera path relativo pelo proxy para representation sem exigir host default" do
    blob = instance_double(ActiveStorage::Blob, signed_id: "signed-blob")
    variation = instance_double(ActiveStorage::Variation, key: "signed-variation")
    filename = ActiveStorage::Filename.new("foto.webp")
    variant = instance_double(ActiveStorage::VariantWithRecord, blob:, variation:, filename:)

    expect(Rails.application.routes.url_helpers)
      .to receive(:rails_blob_representation_proxy_path)
      .with("signed-blob", "signed-variation", filename)
      .and_return("/rails/active_storage/representations/signed/foto.jpg")

    resolver = described_class.new(nil, representation_proxy: true)

    expect(resolver.send(:representation_path, variant)).to eq("/rails/active_storage/representations/signed/foto.jpg")
  end

  it "mantém a rota de redirecionamento quando o proxy é desativado" do
    variant = instance_double(ActiveStorage::VariantWithRecord)

    expect(Rails.application.routes.url_helpers)
      .to receive(:rails_representation_path)
      .with(variant, only_path: true)
      .and_return("/rails/active_storage/representations/redirect/signed/foto.jpg")

    resolver = described_class.new(nil, proxy: false)

    expect(resolver.send(:representation_path, variant)).to eq("/rails/active_storage/representations/redirect/signed/foto.jpg")
  end

  def address_attributes
    {
      logradouro: "Rua CDN",
      bairro: "Centro",
      cidade: "Itapema",
      uf: "SC"
    }
  end
end
