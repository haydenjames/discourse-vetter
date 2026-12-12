# frozen_string_literal: true

# 0.5.0: one row per vetted sign-up, shown on the plugin's Sign-ups tab.
# Rows are kept after a user is deleted (for example by "Delete spammer").
class CreateDiscourseVetterChecks < ActiveRecord::Migration[8.0]
  def up
    create_table :discourse_vetter_checks do |t|
      t.integer :user_id
      t.string :username, null: false
      t.inet :ip_address
      t.string :tier
      t.string :outcome, null: false
      t.text :matches
      t.integer :abuseipdb_score
      t.boolean :dry_run, null: false, default: false
      t.timestamps
    end
    add_index :discourse_vetter_checks, :created_at
    add_index :discourse_vetter_checks, :user_id

    # Copy checks made by earlier versions from user custom fields.
    execute <<~SQL
      INSERT INTO discourse_vetter_checks
        (user_id, username, ip_address, tier, outcome, matches, abuseipdb_score, created_at, updated_at)
      SELECT u.id,
             u.username,
             COALESCE(u.registration_ip_address, u.ip_address),
             CASE
               WHEN m.value ~ '\\((silence|block)\\)' THEN 'silence'
               WHEN COALESCE(m.value, '') <> '' THEN 'review'
             END,
             CASE WHEN COALESCE(m.value, '') = '' THEN 'clean' ELSE 'checked before 0.5.0' END,
             NULLIF(m.value, ''),
             CASE WHEN s.value ~ '^[0-9]+$' THEN s.value::integer END,
             c.value::timestamp,
             c.value::timestamp
      FROM user_custom_fields c
      JOIN users u ON u.id = c.user_id
      LEFT JOIN user_custom_fields m ON m.user_id = u.id AND m.name = 'vetter_matches'
      LEFT JOIN user_custom_fields s ON s.user_id = u.id AND s.name = 'vetter_abuseipdb_score'
      WHERE c.name = 'vetter_checked_at' AND c.value ~ '^[0-9]{4}-'
    SQL
  end

  def down
    drop_table :discourse_vetter_checks
  end
end
