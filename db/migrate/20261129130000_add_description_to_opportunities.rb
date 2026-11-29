class AddDescriptionToOpportunities < ActiveRecord::Migration[8.1]
  def change
    # Truncated notice body. Sources-sought and presolicitation notices often name
    # the incumbent or predecessor contract here, so it is the best offline
    # disambiguator when several awards look like candidate incumbents. Full text
    # stays at SAM, reachable via ui_link.
    add_column :opportunities, :description, :text
  end
end
