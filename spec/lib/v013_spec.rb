# frozen_string_literal: true

RSpec.describe "Vetter 0.13.0", type: :request do
  fab!(:admin)
  fab!(:moderator)

  def staff_deleted(ip, at: 10.days.ago, username: "old_spammer")
    UserHistory.create!(
      action: UserHistory.actions[:delete_user],
      acting_user_id: admin.id,
      ip_address: ip,
      details: "username: #{username}",
      created_at: at,
    )
  end

  describe DiscourseVetter::Sources::History do
    let(:history) { described_class.new }

    before { SiteSetting.vetter_review_deleted_ips = true }

    it "matches IPv4 exactly" do
      staff_deleted("198.51.100.7")
      expect(history.vet("198.51.100.7")&.detail).to include("IP used by old_spammer")
      expect(history.vet("198.51.100.8")).to be_nil
      expect(history.status).to eq("ok")
    end

    it "matches IPv6 anywhere in the same /64" do
      staff_deleted("2001:db8:1:2::abcd")
      match = history.vet("2001:db8:1:2:ffff:eeee:dddd:1")
      expect(match).to be_present
      expect(match.detail).to include("IPv6 /64 used by old_spammer")
      expect(history.vet("2001:db8:1:3::1")).to be_nil
    end

    it "says IP, not /64, when the IPv6 address is the same" do
      staff_deleted("2001:db8::5")
      expect(history.vet("2001:db8::5").detail).to start_with("IP used by")
    end

    it "uses the configurable window" do
      staff_deleted("198.51.100.9", at: 100.days.ago)
      SiteSetting.vetter_review_deleted_ips_days = 90
      expect(history.vet("198.51.100.9")).to be_nil
      SiteSetting.vetter_review_deleted_ips_days = 180
      expect(history.vet("198.51.100.9")).to be_present
    end

    it "treats different spellings of the same address as the same IP" do
      staff_deleted("2001:DB8:0:0:0:0:0:5")
      expect(history.vet("2001:db8::5").detail).to start_with("IP used by")
      staff_deleted("::ffff:198.51.100.30", username: "mapped")
      expect(history.vet("198.51.100.30").detail).to include("IP used by mapped")
    end

    it "reports the newest matching deletion in the same /64" do
      staff_deleted("2001:db8:cc:1::1", at: 60.days.ago, username: "older")
      staff_deleted("2001:db8:cc:1::2", at: 3.days.ago, username: "newer")
      stub_const(DiscourseVetter::Sources::History, "BATCH", 1) do
        expect(history.vet("2001:db8:cc:1::9").detail).to include("newer")
      end
    end

    it "finds an older match behind many newer IPv6 rows" do
      staff_deleted("2001:db8:aa:1::1", at: 50.days.ago, username: "old_one")
      8.times { |n| staff_deleted("2001:db8:bb:#{n}::1", at: 5.days.ago) }
      stub_const(DiscourseVetter::Sources::History, "BATCH", 3) do
        match = history.vet("2001:db8:aa:1::99")
        expect(match&.detail).to include("old_one")
      end
    end

    it "ignores system clean-ups and unreadable addresses" do
      UserHistory.create!(
        action: UserHistory.actions[:delete_user],
        acting_user_id: Discourse.system_user.id,
        ip_address: "2001:db8:9::1",
        details: "username: abandoned",
      )
      staff_deleted("not-an-ip:")
      expect(history.vet("2001:db8:9::2")).to be_nil
      expect(history.status).to eq("ok")
    end
  end

  describe "source status" do
    before do
      SiteSetting.vetter_abuseipdb_api_key = "test-key"
      SiteSetting.vetter_abuseipdb_cache_hours = 24
      SiteSetting.vetter_stopforumspam_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_silence_blocklist_urls = ""
      # A list that is configured but not downloaded yet.
      SiteSetting.vetter_review_blocklist_urls = "https://lists.example.com/never-downloaded.txt"
      SiteSetting.vetter_review_deleted_ips = true
      stub_request(:get, %r{api\.abuseipdb\.com/api/v2/reports}).to_return(
        status: 200,
        body: { data: { results: [] } }.to_json,
      )
    end

    def stub_abuseipdb_ok
      stub_request(:get, %r{api\.abuseipdb\.com/api/v2/check}).to_return(
        status: 200,
        body: { data: { abuseConfidenceScore: 0, totalReports: 0 } }.to_json,
      )
    end

    it "records ok, cached, failed and no_data per source" do
      stub_abuseipdb_ok
      stub_request(:get, /api\.stopforumspam\.org/).to_return(status: 503, body: "")

      first = DiscourseVetter::Vetter.run(ip: "198.51.100.20", email: "a@example.com")
      expect(first.sources).to eq(
        "abuseipdb" => "ok",
        "stopforumspam" => "failed",
        "blocklists" => "no_data",
        "history" => "ok",
      )

      second = DiscourseVetter::Vetter.run(ip: "198.51.100.20", email: "a@example.com")
      expect(second.sources["abuseipdb"]).to eq("cached")
    end

    it "marks AbuseIPDB as failed when it errors, and still lets the sign-up through" do
      SiteSetting.vetter_abuseipdb_cache_hours = 0
      stub_request(:get, %r{api\.abuseipdb\.com/api/v2/check}).to_raise(Excon::Error::Timeout)
      stub_request(:get, /api\.stopforumspam\.org/).to_return(
        status: 200,
        body: { success: 1, ip: { appears: 0 } }.to_json,
      )
      result = DiscourseVetter::Vetter.run(ip: "198.51.100.21", email: nil)
      expect(result.sources["abuseipdb"]).to eq("failed")
      expect(result.sources["stopforumspam"]).to eq("ok")
      expect(result.tier).to be_nil
    end

    it "is saved with the sign-up and returned by the API" do
      stub_abuseipdb_ok
      stub_request(:get, /api\.stopforumspam\.org/).to_return(status: 500, body: "")
      SiteSetting.vetter_enabled = true
      user = Fabricate(:user, registration_ip_address: "198.51.100.22")
      Jobs::VetterCheckUser.new.execute(user_id: user.id)

      check = DiscourseVetter::Check.find_by(user_id: user.id)
      expect(check.sources["stopforumspam"]).to eq("failed")

      sign_in(admin)
      get "/admin/plugins/discourse-vetter/api/checks.json"
      row = response.parsed_body["checks"].find { |c| c["user_id"] == user.id }
      expect(row["sources"]["stopforumspam"]).to eq("failed")
    end
  end

  describe "review outcomes on the Status tab" do
    before do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_dry_run = false
      sign_in(admin)
    end

    # Creates a flagged sign-up whose review item ended in the given state.
    def flagged(status, tier: "review", deleted: false)
      user = Fabricate(:user)
      DiscourseVetter::Check.create!(
        user_id: user.id,
        username: user.username,
        tier: tier,
        outcome: "queued for review",
        dry_run: false,
      )
      ReviewableUser.create!(
        target: user,
        created_by: Discourse.system_user,
        status: ReviewableUser.statuses[status],
      )
      user.destroy! if deleted
    end

    def outcomes
      get "/admin/plugins/discourse-vetter/api/status.json"
      response.parsed_body["outcomes"]
    end

    it "counts what staff did and says when there are too few decisions" do
      flagged(:approved)
      flagged(:rejected, deleted: true)
      flagged(:pending)
      flagged(:ignored)
      o = outcomes
      expect(o).to include(
        "flagged" => 4,
        "approved" => 1,
        "removed" => 1,
        "waiting" => 1,
        "other" => 1,
        "advice" => "too_few",
      )
    end

    it "counts an approved member who was deleted later as approved" do
      flagged(:approved, deleted: true)
      expect(outcomes).to include("approved" => 1, "removed" => 0)
    end

    it "needs 20 decisions before giving advice" do
      19.times { flagged(:rejected) }
      expect(outcomes["advice"]).to eq("too_few")
      flagged(:rejected)
      expect(outcomes["advice"]).not_to eq("too_few")
    end

    it "suggests loosening when half or more were approved" do
      11.times { flagged(:approved) }
      10.times { flagged(:rejected) }
      SiteSetting.vetter_preset = "aggressive"
      expect(outcomes["advice"]).to eq("loosen_preset")
      SiteSetting.vetter_preset = "standard"
      expect(outcomes["advice"]).to eq("loosen_thresholds")
    end

    it "warns first when silenced members were approved" do
      flagged(:approved, tier: "silence")
      20.times { flagged(:rejected) }
      o = outcomes
      expect(o["advice"]).to eq("silence_strict")
      expect(o["silenced_approved"]).to eq(1)
    end

    it "suggests Aggressive when nearly everything flagged was a spammer" do
      22.times { flagged(:rejected) }
      SiteSetting.vetter_preset = "standard"
      expect(outcomes["advice"]).to eq("tighten")
    end

    it "calls a mixed but healthy result balanced, and ignores dry-run rows" do
      4.times { flagged(:approved) }
      20.times { flagged(:rejected) }
      DiscourseVetter::Check.create!(
        username: "dry",
        tier: "review",
        outcome: "dry run",
        dry_run: true,
      )
      o = outcomes
      expect(o["flagged"]).to eq(24)
      expect(o["advice"]).to eq("balanced")
    end
  end
end
