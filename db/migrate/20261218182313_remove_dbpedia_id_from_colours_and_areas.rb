class RemoveDbpediaIdFromColoursAndAreas < ActiveRecord::Migration[8.1]
  def change
    remove_column :areas, :dbpedia_uri, :string
    remove_column :colours, :dbpedia_uri, :string
  end
end
