# frozen_string_literal: true

RSpec.describe Jobs::AbuseipdbCheckUser do
  fab!(:user) { Fabricate(:user, registration_ip_address: "203.0.113.50") }

  before do
    SiteSetting.abuseipdb_enabled = true
    SiteSetting.abuseipdb_api_key = "test-key"
    SiteSetting.abuseipdb_score_threshold = 75
    SiteSetting.abuseipdb_cache_hours = 0
  end

  def stub_check(score:, reports: 3, whitelisted: false, status: 200)
    stub_request(:get, %r{https://api\.abuseipdb\.com/api/v2/check}).to_return(
      status: status,
      body: {
        data: {
          ipAddress: "203.0.113.50",
          abuseConfidenceScore: score,
          totalReports: reports,
          usageType: "Data Center/Web Hosting/Transit",
          isp: "Example Hosting",
          countryCode: "US",
          isWhitelisted: whitelisted,
        },
      }.to_json,
    )
  end

  it "stores the score on the user" do
    stub_check(score: 12)
    described_class.new.execute(user_id: user.id)
    expect(user.reload.custom_fields["abuseipdb_score"]).to eq(12)
    expect(user.custom_fields["abuseipdb_total_reports"]).to eq(3)
  end

  it "takes no action below the threshold" do
    stub_check(score: 74)
    SiteSetting.abuseipdb_action = "silence"
    described_class.new.execute(user_id: user.id)
    expect(user.reload.silenced?).to eq(false)
    expect(UserHistory.where(custom_type: "abuseipdb_check")).to be_empty
  end

  it "only logs in log mode" do
    stub_check(score: 90)
    SiteSetting.abuseipdb_action = "log"
    described_class.new.execute(user_id: user.id)
    expect(UserHistory.where(custom_type: "abuseipdb_check").count).to eq(1)
    expect(user.reload.silenced?).to eq(false)
    expect(ReviewableUser.where(target: user)).to be_empty
  end

  it "queues the user for review in review mode" do
    stub_check(score: 90)
    SiteSetting.abuseipdb_action = "review"
    described_class.new.execute(user_id: user.id)
    reviewable = ReviewableUser.find_by(target: user)
    expect(reviewable).to be_present
    expect(reviewable.reviewable_scores.first.reason).to eq("abuseipdb_high_score")
  end

  it "silences the user in silence mode" do
    stub_check(score: 100)
    SiteSetting.abuseipdb_action = "silence"
    described_class.new.execute(user_id: user.id)
    expect(user.reload.silenced?).to eq(true)
  end

  it "ignores IPs AbuseIPDB marks as whitelisted" do
    stub_check(score: 100, whitelisted: true)
    SiteSetting.abuseipdb_action = "silence"
    described_class.new.execute(user_id: user.id)
    expect(user.reload.silenced?).to eq(false)
  end

  it "fails open when AbuseIPDB errors" do
    stub_check(score: 100, status: 429)
    SiteSetting.abuseipdb_action = "silence"
    expect { described_class.new.execute(user_id: user.id) }.not_to raise_error
    expect(user.reload.silenced?).to eq(false)
  end

  it "skips allowlisted ranges without calling the API" do
    SiteSetting.abuseipdb_ip_allowlist = "203.0.113.0/24"
    described_class.new.execute(user_id: user.id)
    expect(a_request(:get, /api\.abuseipdb\.com/)).not_to have_been_made
  end

  it "skips private addresses" do
    user.update!(registration_ip_address: "192.168.1.10")
    described_class.new.execute(user_id: user.id)
    expect(a_request(:get, /api\.abuseipdb\.com/)).not_to have_been_made
  end

  it "skips staff" do
    user.update!(moderator: true)
    described_class.new.execute(user_id: user.id)
    expect(a_request(:get, /api\.abuseipdb\.com/)).not_to have_been_made
  end

  it "does nothing when the plugin is disabled" do
    SiteSetting.abuseipdb_enabled = false
    described_class.new.execute(user_id: user.id)
    expect(a_request(:get, /api\.abuseipdb\.com/)).not_to have_been_made
  end

  it "uses the cache for repeat IPs" do
    SiteSetting.abuseipdb_cache_hours = 24
    stub_check(score: 10)
    described_class.new.execute(user_id: user.id)
    other = Fabricate(:user, registration_ip_address: "203.0.113.50")
    described_class.new.execute(user_id: other.id)
    expect(a_request(:get, /api\.abuseipdb\.com/)).to have_been_made.once
  end
end
