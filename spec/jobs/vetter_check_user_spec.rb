# frozen_string_literal: true

RSpec.describe Jobs::VetterCheckUser do
  fab!(:user) do
    Fabricate(:user, registration_ip_address: "203.0.113.50", email: "spammer@example.com")
  end

  let(:abuseipdb_url) { %r{https://api\.abuseipdb\.com/api/v2/check} }
  let(:sfs_url) { %r{https://api\.stopforumspam\.org/api} }

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_abuseipdb_api_key = "test-key"
    SiteSetting.vetter_dry_run = false
    SiteSetting.vetter_abuseipdb_review_score = 10
    SiteSetting.vetter_abuseipdb_silence_score = 75
    SiteSetting.vetter_abuseipdb_cache_hours = 0
    stub_request(:get, %r{https://api\.abuseipdb\.com/api/v2/reports}).to_return(
      status: 200,
      body: { data: { results: [] } }.to_json,
    )
  end

  def stub_abuseipdb(score:, reports: 3, whitelisted: false, status: 200)
    stub_request(:get, abuseipdb_url).to_return(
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

  def stub_sfs(email_confidence: nil, ip_confidence: nil)
    body = { success: 1 }
    body[:emailhash] = if email_confidence
      { appears: 1, frequency: 14, confidence: email_confidence, lastseen: "2026-12-01 10:00:00" }
    else
      { appears: 0, frequency: 0 }
    end
    body[:ip] = if ip_confidence
      { appears: 1, frequency: 3, confidence: ip_confidence }
    else
      { appears: 0, frequency: 0 }
    end
    stub_request(:get, sfs_url).to_return(status: 200, body: body.to_json)
  end

  def last_log
    UserHistory.where(custom_type: "vetter_check").order(:id).last
  end

  describe "AbuseIPDB" do
    it "stores the score on the user" do
      stub_abuseipdb(score: 12)
      described_class.new.execute(user_id: user.id)
      expect(user.reload.custom_fields["vetter_abuseipdb_score"]).to eq(12)
    end

    it "takes no action below the screen threshold" do
      stub_abuseipdb(score: 9)
      described_class.new.execute(user_id: user.id)
      expect(user.reload.silenced?).to eq(false)
      expect(ReviewableUser.where(target: user)).to be_empty
      expect(last_log).to be_nil
    end

    it "screens (review queue only) between the two thresholds" do
      stub_abuseipdb(score: 20)
      described_class.new.execute(user_id: user.id)
      reviewable = ReviewableUser.find_by(target: user)
      expect(reviewable.reviewable_scores.first.reason).to eq("vetter_screened")
      expect(user.reload.silenced?).to eq(false)
      expect(last_log.details).to include("tier: review").and include("outcome: queued for review")
    end

    it "blocks (silence and review queue) at the block threshold" do
      stub_abuseipdb(score: 75)
      described_class.new.execute(user_id: user.id)
      reviewable = ReviewableUser.find_by(target: user)
      expect(reviewable.reviewable_scores.first.reason).to eq("vetter_flagged")
      expect(user.reload.silenced?).to eq(true)
      expect(last_log.details).to include("outcome: silenced and queued for review")
    end

    it "only logs in dry run, naming the tier it would have used" do
      SiteSetting.vetter_dry_run = true
      stub_abuseipdb(score: 90)
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include("AbuseIPDB (silence): score 90%").and include(
              "dry run: would silence and queue for review",
            )
      expect(user.reload.silenced?).to eq(false)
      expect(ReviewableUser.where(target: user)).to be_empty
    end

    it "lifts the silence when a moderator approves the user" do
      stub_abuseipdb(score: 90)
      described_class.new.execute(user_id: user.id)
      reviewable = ReviewableUser.find_by(target: user)
      reviewable.perform(Fabricate(:admin), :approve_user)
      expect(user.reload.silenced?).to eq(false)
      expect(user.custom_fields["vetter_silenced"]).to be_blank
    end

    it "does not lift a silence it did not add" do
      UserSilencer.silence(user, Discourse.system_user)
      stub_abuseipdb(score: 90)
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include("already silenced")
      ReviewableUser.find_by(target: user).perform(Fabricate(:admin), :approve_user)
      expect(user.reload.silenced?).to eq(true)
    end

    it "adds its reason to an existing review item (must approve users)" do
      SiteSetting.must_approve_users = true
      user.update!(approved: false)
      existing =
        ReviewableUser.needs_review!(target: user, created_by: Discourse.system_user, payload: {})
      existing.add_score(
        Discourse.system_user,
        ReviewableScore.types[:needs_approval],
        reason: :must_approve_users,
        force_review: true,
      )
      stub_abuseipdb(score: 90)
      described_class.new.execute(user_id: user.id)
      expect(existing.reload.reviewable_scores.pluck(:reason)).to include("vetter_flagged")
      described_class.new.execute(user_id: user.id)
      expect(existing.reload.reviewable_scores.where(reason: "vetter_flagged").count).to eq(1)
    end

    it "ignores IPs AbuseIPDB marks as whitelisted" do
      stub_abuseipdb(score: 100, whitelisted: true)
      described_class.new.execute(user_id: user.id)
      expect(user.reload.silenced?).to eq(false)
    end

    it "fails open when AbuseIPDB errors" do
      stub_abuseipdb(score: 100, status: 429)
      expect { described_class.new.execute(user_id: user.id) }.not_to raise_error
      expect(user.reload.silenced?).to eq(false)
    end

    it "calls the API once per sign-up even without the cache" do
      stub_abuseipdb(score: 5)
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).to have_been_made.once
    end

    it "uses the cache for repeat IPs" do
      SiteSetting.vetter_abuseipdb_cache_hours = 24
      stub_abuseipdb(score: 10)
      described_class.new.execute(user_id: user.id)
      other = Fabricate(:user, registration_ip_address: "203.0.113.50")
      described_class.new.execute(user_id: other.id)
      expect(a_request(:get, abuseipdb_url)).to have_been_made.once
    end

    it "is skipped without an API key" do
      SiteSetting.vetter_abuseipdb_api_key = ""
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end
  end

  describe "StopForumSpam" do
    before do
      SiteSetting.vetter_abuseipdb_api_key = ""
      SiteSetting.vetter_stopforumspam_enabled = true
    end

    it "flags a listed email and sends only its MD5 hash" do
      stub_sfs(email_confidence: 95.5)
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include(
        "StopForumSpam (silence): email listed 14 times, confidence 96%",
      )
      expect(
        a_request(:get, sfs_url).with(
          query: hash_including("emailhash" => Digest::MD5.hexdigest("spammer@example.com")),
        ),
      ).to have_been_made
      expect(a_request(:get, /spammer%40example\.com|spammer@example\.com/)).not_to have_been_made
    end

    it "ignores matches below the screen threshold" do
      stub_sfs(email_confidence: 20, ip_confidence: 24)
      described_class.new.execute(user_id: user.id)
      expect(last_log).to be_nil
    end

    it "screens between the StopForumSpam thresholds" do
      stub_sfs(ip_confidence: 50)
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include("StopForumSpam (review): IP listed 3 times")
      expect(user.reload.silenced?).to eq(false)
    end

    it "flags a listed IP" do
      stub_sfs(ip_confidence: 80)
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include("StopForumSpam (silence): IP listed 3 times")
    end

    it "does not send the IP when IP checks are off" do
      SiteSetting.vetter_stopforumspam_check_ip = false
      stub_sfs
      described_class.new.execute(user_id: user.id)
      expect(
        a_request(:get, sfs_url).with(query: hash_including("ip" => "203.0.113.50")),
      ).not_to have_been_made
    end

    it "fails open on errors" do
      stub_request(:get, sfs_url).to_return(status: 500)
      expect { described_class.new.execute(user_id: user.id) }.not_to raise_error
      expect(user.reload.silenced?).to eq(false)
    end
  end

  describe "blocklists" do
    before do
      # These tests use their own lists; 0.17.0 pre-fills the Vetter list.
      SiteSetting.vetter_review_blocklist_urls = ""
      DiscourseVetter::Sources::Blocklists.clear_cache!
      SiteSetting.vetter_abuseipdb_api_key = ""
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_silence_blocklist_urls = "https://lists.example.com/drop.txt"
      stub_request(:get, "https://lists.example.com/drop.txt").to_return(
        status: 200,
        body: "; Spamhaus DROP\n203.0.113.0/24 ; SBL1234\n198.51.100.7\n",
      )
      DiscourseVetter::Sources::Blocklists.refresh!
    end

    it "flags an IP inside a listed range" do
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include(
        "Blocklist (silence): listed on https://lists.example.com/drop.txt",
      )
      expect(user.reload.silenced?).to eq(true)
    end

    it "uses the screen tier for screen-tier lists" do
      SiteSetting.vetter_silence_blocklist_urls = ""
      SiteSetting.vetter_review_blocklist_urls = "https://lists.example.com/drop.txt"
      DiscourseVetter::Sources::Blocklists.clear_cache!
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include("Blocklist (review)")
      expect(user.reload.silenced?).to eq(false)
    end

    it "does not flag an unlisted IP" do
      user.update!(registration_ip_address: "192.0.2.10")
      described_class.new.execute(user_id: user.id)
      expect(last_log).to be_nil
    end
  end

  describe "multiple sources" do
    it "logs every matching source in one entry" do
      SiteSetting.vetter_stopforumspam_enabled = true
      stub_abuseipdb(score: 20)
      stub_sfs(email_confidence: 99)
      described_class.new.execute(user_id: user.id)
      expect(last_log.details).to include("AbuseIPDB (review)").and include("StopForumSpam (silence)")
      expect(last_log.details).to include("tier: silence")
      expect(UserHistory.where(custom_type: "vetter_check").count).to eq(1)
    end
  end

  describe "skips" do
    it "skips allowlisted ranges without calling any API" do
      SiteSetting.vetter_ip_allowlist = "203.0.113.0/24"
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end

    it "skips private addresses" do
      user.update!(registration_ip_address: "192.168.1.10")
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end

    it "skips staff" do
      user.update!(moderator: true)
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end

    it "skips invited users by default" do
      Fabricate(:invited_user, user: user, invite: Fabricate(:invite))
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end

    it "vets invited users when that skip is turned off" do
      SiteSetting.vetter_skip_invited_users = false
      Fabricate(:invited_user, user: user, invite: Fabricate(:invite))
      stub_abuseipdb(score: 10)
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).to have_been_made.once
    end

    it "skips staged users and bots" do
      staged = Fabricate(:staged, registration_ip_address: "203.0.113.50")
      described_class.new.execute(user_id: staged.id)
      described_class.new.execute(user_id: Discourse.system_user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end

    it "falls back to the last-seen IP when there is no sign-up IP" do
      user.update_columns(registration_ip_address: nil, ip_address: "203.0.113.77")
      stub_abuseipdb(score: 10)
      described_class.new.execute(user_id: user.id)
      expect(
        a_request(:get, abuseipdb_url).with(query: hash_including("ipAddress" => "203.0.113.77")),
      ).to have_been_made
    end

    it "treats IPv4-mapped IPv6 addresses as IPv4" do
      user.update_columns(registration_ip_address: "::ffff:203.0.113.50")
      SiteSetting.vetter_ip_allowlist = "203.0.113.0/24"
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end

    it "does nothing when the plugin is disabled" do
      SiteSetting.vetter_enabled = false
      described_class.new.execute(user_id: user.id)
      expect(a_request(:get, abuseipdb_url)).not_to have_been_made
    end
  end
end
