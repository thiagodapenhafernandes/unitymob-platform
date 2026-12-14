require "rails_helper"

RSpec.describe Habitation::SiteVideos do
  it "normaliza o Shorts sem substituir o vídeo completo nem o tour" do
    property = build(:habitation, videos: ["https://youtu.be/dQw4w9WgXcQ"], tour_virtual: "https://tour.example.com", short_video_url: "  https://www.youtube.com/shorts/_2SaTVBZn0o  ")
    expect(property).to be_valid
    expect(property.public_short_video_url).to eq("https://www.youtube.com/shorts/_2SaTVBZn0o")
    expect(property.videos).to eq(["https://youtu.be/dQw4w9WgXcQ"])
    expect(property.tour_virtual).to eq("https://tour.example.com")
  end

  it "rejeita scripts, páginas e links de tour no campo Shorts" do
    ["javascript:alert(1)", "https://tour.example.com", "https://youtube.com.evil.test/shorts/abc123"].each do |url|
      property = build(:habitation, short_video_url: url)
      expect(property).not_to be_valid
      expect(property.errors[:short_video_url]).to be_present
    end
  end

  it "aceita vídeo direto, Vimeo e Instagram e permite limpar o campo" do
    ["https://cdn.example.com/reel.mp4", "https://vimeo.com/123456", "https://www.instagram.com/reel/ABC123/", ""].each do |url|
      expect(build(:habitation, short_video_url: url)).to be_valid
    end
  end

  it "reaproveita Shorts legados sem alterar os links salvos e prioriza o campo próprio" do
    legacy = "https://www.youtube.com/shorts/dQw4w9WgXcQ"
    property = build(:habitation, videos: ["https://youtu.be/_2SaTVBZn0o", legacy])
    expect(property.public_short_video_url).to eq(legacy)
    property.short_video_url = "https://cdn.example.com/novo.mp4"
    expect(property.public_short_video_url).to eq(property.short_video_url)
  end
end
