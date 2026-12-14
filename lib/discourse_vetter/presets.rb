# frozen_string_literal: true

module ::DiscourseVetter
  # Ready-made sets of thresholds. Choosing a preset fills these settings in;
  # changing any of them manually switches the preset to "custom".
  module Presets
    VALUES = {
      "standard" => {
        "vetter_abuseipdb_review_score" => 20,
        "vetter_abuseipdb_silence_score" => 80,
        "vetter_stopforumspam_review_confidence" => 30,
        "vetter_stopforumspam_silence_confidence" => 80,
        "vetter_review_datacenter_ips" => false,
        "vetter_review_deleted_ips" => true,
        "vetter_skip_invited_users" => true,
      },
      "aggressive" => {
        "vetter_abuseipdb_review_score" => 2,
        "vetter_abuseipdb_silence_score" => 40,
        "vetter_stopforumspam_review_confidence" => 5,
        "vetter_stopforumspam_silence_confidence" => 40,
        "vetter_review_datacenter_ips" => true,
        "vetter_review_deleted_ips" => true,
        "vetter_skip_invited_users" => false,
      },
    }.freeze

    SETTINGS = VALUES["standard"].keys.freeze

    def self.applying?
      Thread.current[:vetter_applying_preset]
    end

    def self.apply!(name)
      values = VALUES[name.to_s]
      return if values.nil?

      Thread.current[:vetter_applying_preset] = true
      values.each { |setting, value| SiteSetting.set(setting, value) }
    ensure
      Thread.current[:vetter_applying_preset] = false
    end

    # Called when one of the preset's settings changes. A hand edit that no
    # longer matches the chosen preset switches it to "custom".
    def self.setting_changed(name, new_value)
      return if applying?
      preset = SiteSetting.vetter_preset
      return if preset == "custom"

      expected = VALUES.dig(preset, name.to_s)
      return if expected.nil? || expected.to_s == new_value.to_s

      Thread.current[:vetter_applying_preset] = true
      SiteSetting.vetter_preset = "custom"
    ensure
      Thread.current[:vetter_applying_preset] = false
    end
  end
end
