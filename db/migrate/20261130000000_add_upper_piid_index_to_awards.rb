class AddUpperPiidIndexToAwards < ActiveRecord::Migration[8.1]
  def change
    # Contract-number lookups in search_awards compare UPPER(piid).
    add_index :awards, "UPPER(piid)", name: "index_awards_on_upper_piid"
  end
end
