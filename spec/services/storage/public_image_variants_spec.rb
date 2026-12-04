require "rails_helper"

RSpec.describe Storage::PublicImageVariants do
  include ActiveSupport::Testing::TimeHelpers
  around do |example|
    previous = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = previous
  end

  let(:tenant) { Tenant.create!(name: "Fotos Web", slug: "fotos-web-#{SecureRandom.hex(3)}") }
  let(:setting) { HomeSetting.instance(tenant: tenant) }

  def attach_image(record, name)
    record.public_send(name).attach(
      io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")),
      filename: "original.png", content_type: "image/png"
    )
    attachment = record.public_send(name)
    attachment.respond_to?(:blob) ? attachment.blob : attachment.blobs.last
  end

  it "gera WebP na fila de mídia, preserva o PNG e publica apenas a derivada" do
    blob = attach_image(setting, :hero_background_desktop)
    original_key = blob.key
    original_checksum = blob.checksum
    options = described_class::HERO.last
    allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).with(tenant: tenant).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:publish_blob!).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:cache_public_blob!)
    version_before = PublicSite::PageVersion.current(tenant.id)

    ActiveStorage::TransformJob.perform_now(blob, options)

    variant_blob = blob.variant(**options).image.blob
    expect(Storage::PublicPropertyPhoto).to have_received(:cache_public_blob!).with(variant_blob)
    expect(variant_blob.content_type).to eq("image/webp")
    expect(variant_blob.metadata["public_web_image"]).to be(true)
    expect(Rails.cache.read(Storage::PublicCdnImageUrl.variant_existence_cache_key(blob.id, variant_blob.id))).to be(true)
    expect(PublicSite::PageVersion.current(tenant.id)).not_to eq(version_before)
    expect(Storage::PublicPropertyPhoto).to have_received(:publish_blob!).with(variant_blob)
    expect(blob.reload.attributes.values_at("key", "checksum", "content_type")).to eq([original_key, original_checksum, "image/png"])
    expect(ActiveStorage::TransformJob.new.queue_name).to eq("media")
    expect(ActiveStorage::TransformJob.new.priority).to eq(-10)

    published_version = PublicSite::PageVersion.current(tenant.id)
    ActiveStorage::TransformJob.perform_now(blob, described_class::HERO.first)
    expect(PublicSite::PageVersion.current(tenant.id)).to eq(published_version)
    travel 31.seconds do
      ActiveStorage::TransformJob.perform_now(blob, described_class::HERO.second)
      expect(PublicSite::PageVersion.current(tenant.id)).not_to eq(published_version)
    end
  end

  it "não publica anexos privados, mesmo com os mesmos tamanhos" do
    blob = attach_image(setting, :navigation_menu_image)
    expect(Storage::PublicPropertyPhoto).not_to receive(:publish_blob!)
    described_class.publish(blob, described_class::HERO.last)
  end

  it "não publica derivadas do original pendente de marca, inclusive jobs já enfileirados" do
    habitation = create(:habitation, tenant: tenant)
    habitation.watermark_photos.attach(
      io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")),
      filename: "pendente.png", content_type: "image/png"
    )
    blob = habitation.watermark_photos.blobs.first
    expect(Storage::PublicPropertyPhoto).not_to receive(:publish_blob!)
    described_class.publish(blob, described_class::CARD.first)
  end

  it "respeita a configuração da conta que proíbe fotos públicas" do
    blob = attach_image(setting, :hero_background_desktop)
    allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).with(tenant: tenant).and_return(false)
    expect(Storage::PublicPropertyPhoto).not_to receive(:publish_blob!)
    described_class.publish(blob, described_class::HERO.last)
  end

  it "ignora anexos órfãos e publica pela vinculação válida" do
    habitation = create(:habitation, tenant: tenant)
    habitation.photos.attach(
      io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")),
      filename: "original.png", content_type: "image/png"
    )
    blob = habitation.photos.blobs.first
    habitation.delete
    setting.hero_background_desktop.attach(blob)
    options = described_class::HERO.last
    allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).with(tenant: tenant).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:publish_blob!).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:cache_public_blob!)
    blob.variant(**options).processed

    expect { described_class.publish(blob, options) }.not_to raise_error
    expect(Storage::PublicPropertyPhoto).to have_received(:publish_blob!)
  end

  it "descarta silenciosamente blobs com apenas anexos órfãos" do
    habitation = create(:habitation, tenant: tenant)
    habitation.photos.attach(
      io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")),
      filename: "original.png", content_type: "image/png"
    )
    blob = habitation.photos.blobs.first
    habitation.delete

    expect(Storage::PublicPropertyPhoto).not_to receive(:publish_blob!)
    expect { described_class.publish(blob, described_class::CARD.first) }.not_to raise_error
  end

  it "mantém o fallback quando o storage não permite publicação" do
    blob = attach_image(setting, :hero_background_desktop)
    options = described_class::HERO.last
    blob.variant(**options).processed
    allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:publish_blob!).and_return(false)
    described_class.publish(blob, options)
    expect(blob.variant(**options).image.blob.metadata["public_web_image"]).not_to be(true)
  end

  it "publica a galeria já processada sem recriar a foto e preserva o original" do
    property = create(:habitation, tenant: tenant)
    blob = attach_image(property, :photos)
    options = described_class::GALLERY.first
    variant_blob = blob.variant(**options).processed.image.blob
    original = blob.attributes.slice("key", "checksum", "content_type")
    allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).with(tenant: tenant).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:publish_blob!).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:cache_public_blob!)

    2.times { described_class.publish(blob, options) }

    expect(Storage::PublicPropertyPhoto).to have_received(:publish_blob!).with(variant_blob).once
    expect(variant_blob.reload.metadata["public_web_image"]).to be(true)
    expect(blob.reload.attributes.slice("key", "checksum", "content_type")).to eq(original)
  end

  it "não publica galeria de documento privado, foto oculta ou imóvel indisponível" do
    property = create(:habitation, tenant: tenant)
    blob = attach_image(property, :photos)
    attachment = property.photos.first
    property.update!(site_hidden_photo_ids: [attachment.id])
    expect(Storage::PublicPropertyPhoto).not_to receive(:publish_blob!)
    described_class.publish(blob, described_class::GALLERY.first)

    property.update!(site_hidden_photo_ids: [], exibir_no_site_flag: false)
    described_class.publish(blob, described_class::GALLERY.first)
    private_blob = attach_image(setting, :navigation_menu_image)
    described_class.publish(private_blob, described_class::GALLERY.first)
  end
end
