# frozen_string_literal: true

# 0.4.0 renamed settings so the admin labels read clearly ("review" and
# "silence" instead of "screen" and "block"). Carry existing values over.
class RenameVetterSettingsV04 < ActiveRecord::Migration[8.0]
  RENAMES = {
    "vetter_abuseipdb_screen_threshold" => "vetter_abuseipdb_review_score",
    "vetter_abuseipdb_block_threshold" => "vetter_abuseipdb_silence_score",
    "vetter_stopforumspam_screen_threshold" => "vetter_stopforumspam_review_confidence",
    "vetter_stopforumspam_block_threshold" => "vetter_stopforumspam_silence_confidence",
    "vetter_blocklist_urls" => "vetter_silence_blocklist_urls",
    "vetter_screen_blocklist_urls" => "vetter_review_blocklist_urls",
    "vetter_abuseipdb_report_blocked_ips" => "vetter_report_blocked_ips",
    "vetter_abuseipdb_report_categories" => "vetter_report_categories",
    "vetter_abuseipdb_report_comment" => "vetter_report_comment",
  }

  def up
    RENAMES.each do |old_name, new_name|
      execute <<~SQL
        UPDATE site_settings SET name = '#{new_name}'
        WHERE name = '#{old_name}'
          AND NOT EXISTS (SELECT 1 FROM site_settings WHERE name = '#{new_name}')
      SQL
    end

    # "vetter_abuseipdb_enabled" was removed: AbuseIPDB is now on whenever a key
    # is set. If an admin had explicitly turned AbuseIPDB off, keep it off by
    # removing the key rather than silently starting lookups.
    disabled =
      DB.query_single(
        "SELECT 1 FROM site_settings WHERE name = 'vetter_abuseipdb_enabled' AND value IN ('f', 'false')",
      ).any?
    execute "DELETE FROM site_settings WHERE name = 'vetter_abuseipdb_api_key'" if disabled
    execute "DELETE FROM site_settings WHERE name = 'vetter_abuseipdb_enabled'"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
