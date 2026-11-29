class AddCaptureFieldsToAwards < ActiveRecord::Migration[8.1]
  def change
    # From the USAspending bulk contract CSV (EndDateSync). NULL means not reported.
    change_table :awards, bulk: true do |t|
      t.string :set_aside_code
      t.string :set_aside
      t.integer :offers_received
      t.string :extent_competed_code
      t.string :extent_competed
      t.string :parent_idv_piid
      t.string :pricing_type
      t.string :awarding_office
      t.boolean :incumbent_small_business
      t.string :solicitation_number
    end
    add_index :awards, :set_aside_code
    add_index :awards, :parent_idv_piid
    add_index :awards, :offers_received
  end
end
