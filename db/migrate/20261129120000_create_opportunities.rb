class CreateOpportunities < ActiveRecord::Migration[8.1]
  def change
    create_table :opportunities do |t|
      t.string :notice_id, null: false          # SAM NoticeId, the upsert key
      t.string :solicitation_number             # Sol#, stripped; often blank
      t.text :title
      t.string :notice_type                     # Type (e.g. "Sources Sought")
      t.string :base_type                        # BaseType
      t.datetime :posted_at                      # PostedDate
      t.datetime :response_deadline              # ResponseDeadLine (may be blank)
      t.string :naics_code
      t.string :set_aside_code                  # SetASideCode
      t.string :set_aside                        # SetASide (human label)
      t.string :agency_cgac                      # CGAC: joins to agencies.toptier_code
      t.string :agency_name                      # Department/Ind.Agency (display)
      t.string :sub_tier                         # Sub-Tier (display)
      t.string :award_number                     # AwardNumber (award notices only)
      t.string :ui_link                          # Link: public sam.gov notice URL
      t.boolean :active                          # Active = Yes/No
      t.date :archive_date                       # ArchiveDate
      t.jsonb :raw, null: false, default: {}      # source row, minus the full Description blob

      t.timestamps
    end
    add_index :opportunities, :notice_id, unique: true
    add_index :opportunities, [ :agency_cgac, :naics_code ] # follow-on candidate lookup
    add_index :opportunities, :naics_code
    add_index :opportunities, :response_deadline
    add_index :opportunities, :solicitation_number
  end
end
