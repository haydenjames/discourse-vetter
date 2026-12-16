# frozen_string_literal: true

RSpec.describe Jobs::VetterCheckUser do
  fab!(:user) { Fabricate(:user, registration_ip_address: "203.0.113.50") }

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_abuseipdb_api_key = "test-key"
    SiteSetting.vetter_abuseipdb_cache_hours = 0
    SiteSetting.vetter_stopforumspam_enabled = false
    SiteSetting.vetter_blocklists_enabled = false
    stub_request(:get, %r{https://api\.abuseipdb\.com/api/v2/reports}).to_return(
      status: 200,
      body: {
        data: {
          results: [{ categories: [18, 10] }, { categories: [10, 21] }, { categories: [10] }],
        },
      }.to_json,
    )
  end

  def stub_abuseipdb(score, usage: "Fixed Line ISP", isp: "Example ISP", country: "US")
    stub_request(:get, %r{https://api\.abuseipdb\.com/api/v2/check}).to_return(
      status: 200,
      headers: {
        "X-RateLimit-Limit" => "1000",
        "X-RateLimit-Remaining" => "987",
      },
      body: {
        data: {
          abuseConfidenceScore: score,
          totalReports: 1,
          numDistinctUsers: 1,
          lastReportedAt: "2026-12-12T10:00:00+00:00",
          usageType: usage,
          isp: isp,
          countryCode: country,
        },
      }.to_json,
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
    old =
      DiscourseVetter::Check.create!(username: "old", outcome: "clean", created_at: 181.days.ago)
    recent = DiscourseVetter::Check.create!(username: "new", outcome: "clean")
    Jobs::VetterCleanupChecks.new.execute({})
    expect(DiscourseVetter::Check.exists?(old.id)).to eq(false)
    expect(DiscourseVetter::Check.exists?(recent.id)).to eq(true)
  end

  it "stores the network type, provider and country" do
    stub_abuseipdb(0, usage: "Data Center/Web Hosting/Transit", isp: "Vultr Holdings LLC")
    described_class.new.execute(user_id: user.id)
    expect(DiscourseVetter::Check.last).to have_attributes(
      usage_type: "Data Center/Web Hosting/Transit",
      isp: "Vultr Holdings LLC",
      country_code: "US",
    )
  end

  describe "data center IPs" do
    before { SiteSetting.vetter_dry_run = false }

    it "are not flagged by default" do
      stub_abuseipdb(0, usage: "Data Center/Web Hosting/Transit")
      described_class.new.execute(user_id: user.id)
      expect(DiscourseVetter::Check.last.tier).to be_nil
    end

    it "are sent to review when the option is on" do
      SiteSetting.vetter_review_datacenter_ips = true
      stub_abuseipdb(0, usage: "Data Center/Web Hosting/Transit", isp: "Vultr Holdings LLC")
      described_class.new.execute(user_id: user.id)

      check = DiscourseVetter::Check.last
      expect(check.tier).to eq("review")
      expect(check.matches).to include("data center or hosting IP (Vultr Holdings LLC, US)")
      expect(user.silenced?).to eq(false)
      expect(ReviewableUser.find_by(target: user)).to be_present
    end

    it "also explain a hosting IP when the score only reached review" do
      SiteSetting.vetter_review_datacenter_ips = true
      stub_abuseipdb(20, usage: "Data Center/Web Hosting/Transit")
      described_class.new.execute(user_id: user.id)
      check = DiscourseVetter::Check.last
      expect(check.tier).to eq("review")
      expect(check.matches).to include("AbuseIPDB (review): score 20%").and include("data center")
    end

    it "leave home connections alone" do
      SiteSetting.vetter_review_datacenter_ips = true
      stub_abuseipdb(0, usage: "Fixed Line ISP")
      described_class.new.execute(user_id: user.id)
      expect(DiscourseVetter::Check.last.tier).to be_nil
    end

    it "still silence on a high score" do
      SiteSetting.vetter_review_datacenter_ips = true
      stub_abuseipdb(90, usage: "Data Center/Web Hosting/Transit")
      described_class.new.execute(user_id: user.id)
      expect(DiscourseVetter::Check.last.tier).to eq("silence")
      expect(DiscourseVetter::Check.last.matches).not_to include("data center")
    end
  end

  describe "IP history" do
    fab!(:admin)

    before do
      SiteSetting.vetter_dry_run = false
      stub_abuseipdb(0)
    end

    def deletion(by:, ip: "203.0.113.50", at: 1.day.ago)
      UserHistory.create!(
        action: UserHistory.actions[:delete_user],
        acting_user_id: by.id,
        ip_address: ip,
        details: "id: 999\nusername: oldspammer",
        created_at: at,
      )
    end

    it "sends a sign-up to review when staff deleted an account with the same IP" do
      deletion(by: admin)
      described_class.new.execute(user_id: user.id)
      check = DiscourseVetter::Check.last
      expect(check.tier).to eq("review")
      expect(check.matches).to include("History (review): IP used by oldspammer, deleted by staff")
    end

    it "ignores automatic deletions by the system" do
      deletion(by: Discourse.system_user)
      described_class.new.execute(user_id: user.id)
      expect(DiscourseVetter::Check.last.tier).to be_nil
    end

    it "ignores deletions older than 180 days and other IPs" do
      deletion(by: admin, at: 181.days.ago)
      deletion(by: admin, ip: "198.51.100.7")
      described_class.new.execute(user_id: user.id)
      expect(DiscourseVetter::Check.last.tier).to be_nil
    end

    it "can be turned off" do
      SiteSetting.vetter_review_deleted_ips = false
      deletion(by: admin)
      described_class.new.execute(user_id: user.id)
      expect(DiscourseVetter::Check.last.tier).to be_nil
    end
  end

  it "stores AbuseIPDB categories, last report and short labels" do
    SiteSetting.vetter_dry_run = true
    stub_abuseipdb(40)
    described_class.new.execute(user_id: user.id)

    check = DiscourseVetter::Check.last
    expect(check.abuseipdb_categories).to eq("Web Spam, Brute-Force, Web App Attack")
    expect(check.abuseipdb_reports).to eq(1)
    expect(check.abuseipdb_last_reported_at).to be_present
    finding = check.findings.first
    expect(finding).to include(
      "label" => "AbuseIPDB",
      "short" => "Web Spam · Brute-Force",
      "link" => "abuseipdb",
      "tier" => "review",
      "ip_related" => true,
    )
  end

  describe "review note" do
    before { SiteSetting.vetter_dry_run = false }

    it "adds the exact reasons as a note on the review item, once" do
      stub_abuseipdb(40, usage: "Data Center/Web Hosting/Transit", isp: "Vultr Holdings LLC")
      described_class.new.execute(user_id: user.id)
      described_class.new.execute(user_id: user.id)

      reviewable = ReviewableUser.find_by(target: user)
      notes = reviewable.reviewable_notes.pluck(:content)
      expect(notes.size).to eq(1)
      expect(notes.first).to start_with(
        "Vetter: Sent to review: AbuseIPDB score 40% reached the review threshold " \
          "(#{SiteSetting.vetter_abuseipdb_review_score}%). · " \
          "AbuseIPDB 40% from 1 reports (Web Spam, Brute-Force, Web App Attack)",
      )
      expect(notes.first.scan("AbuseIPDB 40% from").size).to eq(1)
      expect(notes.first).to include("Network: Data Center · Vultr Holdings LLC · US")
    end

    it "names the data center rule when that is the only reason" do
      SiteSetting.vetter_review_datacenter_ips = true
      stub_abuseipdb(0, usage: "Data Center/Web Hosting/Transit", isp: "Akamai Technologies, Inc.")
      described_class.new.execute(user_id: user.id)

      note = ReviewableUser.find_by(target: user).reviewable_notes.pick(:content)
      expect(note).to start_with(
        "Vetter: Sent to review: data center or hosting IP, and data center sign-ups " \
          "are set to be reviewed. · AbuseIPDB 0% from 1 reports",
      )
      expect(DiscourseVetter::Check.last.findings.first["reason"]).to eq(
        "data center or hosting IP, and data center sign-ups are set to be reviewed",
      )
    end

    it "says the account was silenced when a silence threshold fired" do
      SiteSetting.vetter_abuseipdb_silence_score = 80
      stub_abuseipdb(90)
      described_class.new.execute(user_id: user.id)

      note = ReviewableUser.find_by(target: user).reviewable_notes.pick(:content)
      expect(note).to start_with(
        "Vetter: Silenced and sent to review: AbuseIPDB score 90% reached the silence " \
          "threshold (80%).",
      )
    end

    it "adds no note in dry run" do
      SiteSetting.vetter_dry_run = true
      stub_abuseipdb(40)
      described_class.new.execute(user_id: user.id)
      expect(ReviewableNote.count).to eq(0)
    end
  end
end
