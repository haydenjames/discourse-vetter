# frozen_string_literal: true

RSpec.describe DiscourseVetter::Presets do
  before { SiteSetting.vetter_enabled = true }

  it "starts on standard with its values as defaults" do
    expect(SiteSetting.vetter_preset).to eq("standard")
    described_class::VALUES["standard"].each do |name, value|
      expect(SiteSetting.public_send(name)).to eq(value)
    end
  end

  it "fills in the aggressive values when that preset is chosen" do
    SiteSetting.vetter_preset = "aggressive"
    expect(SiteSetting.vetter_abuseipdb_review_score).to eq(2)
    expect(SiteSetting.vetter_abuseipdb_silence_score).to eq(40)
    expect(SiteSetting.vetter_stopforumspam_review_confidence).to eq(5)
    expect(SiteSetting.vetter_stopforumspam_silence_confidence).to eq(40)
    expect(SiteSetting.vetter_review_datacenter_ips).to eq(true)
    expect(SiteSetting.vetter_skip_invited_users).to eq(false)
    expect(SiteSetting.vetter_preset).to eq("aggressive")
  end

  it "switches to custom when a threshold is changed manually" do
    SiteSetting.vetter_preset = "aggressive"
    SiteSetting.vetter_abuseipdb_review_score = 3
    expect(SiteSetting.vetter_preset).to eq("custom")
    expect(SiteSetting.vetter_abuseipdb_review_score).to eq(3)
  end

  it "stays on the preset when a value is set to what the preset already has" do
    SiteSetting.vetter_preset = "aggressive"
    SiteSetting.vetter_abuseipdb_silence_score = 40
    expect(SiteSetting.vetter_preset).to eq("aggressive")
  end

  it "choosing custom leaves the current values alone" do
    SiteSetting.vetter_preset = "aggressive"
    SiteSetting.vetter_preset = "custom"
    expect(SiteSetting.vetter_abuseipdb_review_score).to eq(2)
  end

  it "can go back to standard" do
    SiteSetting.vetter_preset = "aggressive"
    SiteSetting.vetter_preset = "standard"
    expect(SiteSetting.vetter_abuseipdb_review_score).to eq(20)
    expect(SiteSetting.vetter_review_datacenter_ips).to eq(false)
  end
end
