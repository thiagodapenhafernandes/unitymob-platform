require "rails_helper"

RSpec.describe "Entrega da galeria pública", type: :request do
  before do
    host! "localhost"
    allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).and_return(true)
    allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).and_call_original
    allow_any_instance_of(HabitationsController).to receive(:social_image_url_accessible?).and_return(true)
  end

  Tenant::PUBLIC_SITE_THEMES.each_key do |theme|
    it "mantém CDN, original e fallback da galeria no tema #{theme}" do
      tenant = Tenant.default
      tenant.update!(public_site_theme: theme)
      property = create(:habitation, tenant: tenant)
      property.photos.attach(io: File.open(Rails.root.join("spec/fixtures/files/watermark.png")),
        filename: "gallery.png", content_type: "image/png")
      blob = property.photos.first.blob
      options = { resize_to_limit: [1200, 900], format: :webp }
      variant_blob = blob.variant(**options).processed.image.blob
      variant_blob.update!(metadata: { "public_web_image" => true, "public_web_cache" => true })
      url = "https://bucket-owner.example/#{variant_blob.key}"
      allow(Storage::PublicPropertyPhoto).to receive(:public_url_for_blob).with(variant_blob, tenant: tenant).and_return(url)

      get habitation_path(property)
      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)
      gallery = document.at_css(".public-theme-property-gallery")
      expect(gallery.at_css("img[fetchpriority='high']")["src"]).to eq(url)
      expect(gallery.at_css("a[data-fancybox]")["href"]).to include("/rails/active_storage/blobs/")

      allow(Storage::PublicPropertyPhoto).to receive(:public_photos_enabled?).and_return(false)
      get habitation_path(property)
      expect(response).to have_http_status(:ok)
      primary = Nokogiri::HTML(response.body).at_css(".public-theme-property-gallery img[fetchpriority='high']")
      expect(primary["src"]).to include("/rails/active_storage/representations/")
    end
  end
end
