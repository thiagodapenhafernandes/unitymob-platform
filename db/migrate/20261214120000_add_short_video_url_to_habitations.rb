class AddShortVideoUrlToHabitations < ActiveRecord::Migration[7.1]
  def change
    add_column :habitations, :short_video_url, :string
  end
end
