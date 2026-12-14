# frozen_string_literal: true

# 0.7.0: structured match data (short labels for the Sign-ups tab) and more
# AbuseIPDB context (reports, last reported, categories).
class AddFindingsToDiscourseVetterChecks < ActiveRecord::Migration[8.0]
  def change
    add_column :discourse_vetter_checks, :findings, :jsonb
    add_column :discourse_vetter_checks, :abuseipdb_reports, :integer
    add_column :discourse_vetter_checks, :abuseipdb_last_reported_at, :datetime
    add_column :discourse_vetter_checks, :abuseipdb_categories, :string
  end
end
