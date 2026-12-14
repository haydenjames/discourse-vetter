# frozen_string_literal: true

require_relative "../../db/migrate/20261214130000_pin_vetter_thresholds_before_presets"

RSpec.describe PinVetterThresholdsBeforePresets do
  def value(name)
    DB.query_single("SELECT value FROM site_settings WHERE name = ?", name).first
  end

  before { DB.exec("DELETE FROM site_settings WHERE name LIKE 'vetter\\_%'") }

  it "does nothing on a new install" do
    described_class.new.up
    expect(value("vetter_preset")).to be_nil
    expect(value("vetter_abuseipdb_review_score")).to be_nil
  end

  it "keeps an existing forum's old defaults and marks it custom" do
    DB.exec(<<~SQL)
      INSERT INTO site_settings (name, data_type, value, created_at, updated_at)
      VALUES ('vetter_enabled', 5, 't', NOW(), NOW()),
             ('vetter_abuseipdb_silence_score', 3, '60', NOW(), NOW())
    SQL
    described_class.new.up
    expect(value("vetter_abuseipdb_review_score")).to eq("10")
    expect(value("vetter_abuseipdb_silence_score")).to eq("60")
    expect(value("vetter_stopforumspam_review_confidence")).to eq("25")
    expect(value("vetter_preset")).to eq("custom")
  end
end
