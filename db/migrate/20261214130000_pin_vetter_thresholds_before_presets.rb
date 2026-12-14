# frozen_string_literal: true

# 0.9.0 adds presets and makes "standard" the default, which changes the
# default thresholds (AbuseIPDB 20 / 80 instead of 10 / 75, StopForumSpam
# 30 / 80 instead of 25 / 75). Forums that already use the plugin keep exactly the
# values they had: any threshold still on its old default is written out
# explicitly, and their preset is set to "custom". New installs start on
# "standard".
class PinVetterThresholdsBeforePresets < ActiveRecord::Migration[8.0]
  OLD_DEFAULTS = {
    "vetter_abuseipdb_review_score" => [3, "10"],
    "vetter_abuseipdb_silence_score" => [3, "75"],
    "vetter_stopforumspam_review_confidence" => [3, "25"],
    "vetter_stopforumspam_silence_confidence" => [3, "75"],
  }

  def up
    existing = DB.query_single("SELECT 1 FROM site_settings WHERE name LIKE 'vetter\\_%' LIMIT 1").any?
    return unless existing

    OLD_DEFAULTS.each do |name, (data_type, value)|
      execute <<~SQL
        INSERT INTO site_settings (name, data_type, value, created_at, updated_at)
        SELECT '#{name}', #{data_type}, '#{value}', NOW(), NOW()
        WHERE NOT EXISTS (SELECT 1 FROM site_settings WHERE name = '#{name}')
      SQL
    end

    execute <<~SQL
      INSERT INTO site_settings (name, data_type, value, created_at, updated_at)
      SELECT 'vetter_preset', 7, 'custom', NOW(), NOW()
      WHERE NOT EXISTS (SELECT 1 FROM site_settings WHERE name = 'vetter_preset')
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
