# frozen_string_literal: true

RSpec.describe Jobs::VetterCheckUser do
  fab!(:user) { Fabricate(:user, registration_ip_address: "203.0.113.50") }

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_abuseipdb_api_key = "test-key"
    SiteSetting.vetter_abuseipdb_cache_hours = 0
    SiteSetting.vetter_stopforumspam_enabled = false
    SiteSetting.vetter_blocklists_enabled = false
  end

  def stub_abuseipdb(score)
    stub_request(:get, %r{https://api\.abuseipdb\.com/api/v2/check}).to_return(
      status: 200,
      headers: {
        "X-RateLimit-Limit" => "1000",
        "X-RateLimit-Remaining" => "987",
      },
      body: { data: { abuseConfidenceScore: score, totalReports: 1 } }.to_json,
    )
  end

  it "records clean sign-ups with their AbuseIPDB score" do
    stub_abuseipdb(0)
    described_class.new.execute(user_id: user.id)

    check = DiscourseVetter::Check.last
    expect(check).to have_attributes(
      user_id: user.id,
      username: user.username,
      tier: nil,
      outcome: "clean",
      abuseipdb_score: 0,
    )
    expect(check.ip_address.to_s).to eq("203.0.113.50")
    expect(UserHistory.where(custom_type: "vetter_check")).to be_empty
  end

  it "records flagged sign-ups with tier, outcome and matches" do
    SiteSetting.vetter_dry_run = true
    stub_abuseipdb(90)
    described_class.new.execute(user_id: user.id)

    check = DiscourseVetter::Check.last
    expect(check.tier).to eq("silence")
    expect(check.dry_run).to eq(true)
    expect(check.outcome).to start_with("dry run: would silence")
    expect(check.matches).to include("AbuseIPDB (silence): score 90%")
  end

  it "keeps the row after the user is deleted" do
    stub_abuseipdb(0)
    described_class.new.execute(user_id: user.id)
    UserDestroyer.new(Discourse.system_user).destroy(user)
    expect(DiscourseVetter::Check.where(username: user.username)).to exist
  end

  it "remembers the AbuseIPDB quota from the response headers" do
    stub_abuseipdb(0)
    described_class.new.execute(user_id: user.id)
    expect(DiscourseVetter::Sources::Abuseipdb.quota).to include(
      "limit" => 1000,
      "remaining" => 987,
    )
  end

  it "deletes rows older than 180 days" do
    old = DiscourseVetter::Check.create!(username: "old", outcome: "clean", created_at: 181.days.ago)
    recent = DiscourseVetter::Check.create!(username: "new", outcome: "clean")
    Jobs::VetterCleanupChecks.new.execute({})
    expect(DiscourseVetter::Check.exists?(old.id)).to eq(false)
    expect(DiscourseVetter::Check.exists?(recent.id)).to eq(true)
  end
end
