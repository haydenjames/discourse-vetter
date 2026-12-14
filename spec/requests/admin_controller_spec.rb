# frozen_string_literal: true

RSpec.describe DiscourseVetter::AdminController do
  fab!(:admin)
  fab!(:moderator)
  fab!(:user)

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_abuseipdb_api_key = "test-key"
    SiteSetting.vetter_abuseipdb_cache_hours = 0
    SiteSetting.vetter_stopforumspam_enabled = false
    SiteSetting.vetter_blocklists_enabled = false
    stub_request(:get, %r{https://api\.abuseipdb\.com/api/v2/reports}).to_return(
      status: 200,
      body: { data: { results: [] } }.to_json,
    )
  end

  describe "access" do
    it "is admin only" do
      sign_in(moderator)
      get "/admin/plugins/discourse-vetter/api/checks.json"
      expect(response.status).to eq(404)
    end
  end

  describe "#checks" do
    before { sign_in(admin) }

    fab!(:clean_check) do
      DiscourseVetter::Check.create!(user_id: user.id, username: user.username, outcome: "clean")
    end
    fab!(:flagged_check) do
      DiscourseVetter::Check.create!(
        user_id: -999,
        username: "gone",
        tier: "silence",
        outcome: "dry run: would silence and queue for review",
        matches: "StopForumSpam (silence): email listed | AbuseIPDB (review): score 20%",
      )
    end

    it "lists checks newest first, flags deleted users" do
      get "/admin/plugins/discourse-vetter/api/checks.json"
      expect(response.status).to eq(200)
      json = response.parsed_body
      expect(json["total"]).to eq(2)
      expect(json["checks"].map { |c| c["username"] }).to eq(%w[gone] + [user.username])
      expect(json["checks"].first["user_id"]).to be_nil
      expect(json["checks"].first["matches"].size).to eq(2)
      expect(json["checks"].last["user_id"]).to eq(user.id)
    end

    it "can show one user's sign-ups (Open in Vetter from the review queue)" do
      get "/admin/plugins/discourse-vetter/api/checks.json", params: { username: "GONE" }
      json = response.parsed_body
      expect(json["checks"].map { |c| c["username"] }).to eq(%w[gone])
      expect(json["username"]).to eq("GONE")
    end

    it "filters" do
      get "/admin/plugins/discourse-vetter/api/checks.json", params: { filter: "flagged" }
      expect(response.parsed_body["checks"].map { |c| c["username"] }).to eq(%w[gone])
      get "/admin/plugins/discourse-vetter/api/checks.json", params: { filter: "review" }
      expect(response.parsed_body["total"]).to eq(0)
    end

    it "shows the current state and counts, and filters waiting items" do
      reviewable = ReviewableUser.needs_review!(target: user, created_by: Discourse.system_user)
      flagged_user_check =
        DiscourseVetter::Check.create!(
          user_id: user.id,
          username: user.username,
          ip_address: "203.0.113.20",
          tier: "review",
          outcome: "queued for review",
        )
      ScreenedIpAddress.create!(ip_address: "203.0.113.20", action_type: ScreenedIpAddress.actions[:block])
      StaffActionLogger.new(Discourse.system_user).log_custom("vetter_report", { ip: "203.0.113.20" })

      get "/admin/plugins/discourse-vetter/api/checks.json", params: { filter: "waiting" }
      json = response.parsed_body
      expect(json["checks"].map { |c| c["id"] }).to eq([flagged_user_check.id])
      expect(json["counts"]).to include("all" => 3, "flagged" => 2, "waiting" => 1)
      state = json["checks"].first["state"]
      expect(state).to include(
        "review_status" => "pending",
        "reviewable_id" => reviewable.id,
        "blocked" => true,
        "reported" => true,
        "deleted" => false,
      )

      reviewable.perform(admin, :approve_user)
      get "/admin/plugins/discourse-vetter/api/checks.json"
      row = response.parsed_body["checks"].find { |c| c["id"] == flagged_user_check.id }
      expect(row["state"]).to include("review_status" => "approved", "decided_by" => admin.username)
      expect(response.parsed_body["counts"]["waiting"]).to eq(0)
    end

    it "links the review item" do
      reviewable = ReviewableUser.needs_review!(target: user, created_by: Discourse.system_user)
      get "/admin/plugins/discourse-vetter/api/checks.json"
      row = response.parsed_body["checks"].find { |c| c["username"] == user.username }
      expect(row["state"]["reviewable_id"]).to eq(reviewable.id)
    end
  end

  describe "#status" do
    before { sign_in(admin) }

    it "reports mode, counts and lists without credentials" do
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_review_blocklist_urls = "https://user:secret@lists.example.com/raw"
      DiscourseVetter::Check.create!(username: "x", outcome: "clean")

      get "/admin/plugins/discourse-vetter/api/status.json"
      json = response.parsed_body
      expect(json["dry_run"]).to eq(SiteSetting.vetter_dry_run)
      expect(json["last_7_days"]["checked"]).to eq(1)
      expect(json["abuseipdb"]["enabled"]).to eq(true)
      expect(response.body).not_to include("secret")
      expect(json["blocklists"]["lists"].map { |l| l["tier"] }).to include("review")
    end

    it "reports blocked IPs and their expiry" do
      ScreenedIpAddress.create!(ip_address: "203.0.113.77", action_type: ScreenedIpAddress.actions[:block])
      SiteSetting.max_age_unmatched_ips = 180
      get "/admin/plugins/discourse-vetter/api/status.json"
      expect(response.parsed_body["blocked_ips"]).to include("count" => 1, "expire_days" => 180)
    end

    it "counts reports to AbuseIPDB" do
      StaffActionLogger.new(Discourse.system_user).log_custom("vetter_report", { ip: "203.0.113.30" })
      get "/admin/plugins/discourse-vetter/api/status.json"
      reports = response.parsed_body["reports"]
      expect(reports).to include("today" => 1, "last_7_days" => 1, "total" => 1)
      expect(reports["recent"].first["ip"]).to eq("203.0.113.30")
    end

    it "shows the size of lists downloaded before status was recorded" do
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_silence_blocklist_urls = "https://lists.example.com/raw"
      url = DiscourseVetter::Sources::Blocklists.urls.first
      Discourse.redis.setex(DiscourseVetter::Sources::Blocklists.key(url), 60, { "4" => [[1, 2]], "6" => [] }.to_json)
      Discourse.redis.setex(DiscourseVetter::Sources::Blocklists.version_key(url), 60, "v1")
      DiscourseVetter::Sources::Blocklists.clear_cache!

      get "/admin/plugins/discourse-vetter/api/status.json"
      list = response.parsed_body["blocklists"]["lists"].first
      expect(list).to include("entries" => 1, "earlier" => true)
    end
  end

  describe "#preset" do
    it "is admin only" do
      sign_in(moderator)
      put "/admin/plugins/discourse-vetter/api/preset.json", params: { preset: "aggressive" }
      expect(response.status).to eq(404)
      expect(SiteSetting.vetter_preset).to eq("standard")
    end

    it "applies a preset and returns the new values" do
      sign_in(admin)
      put "/admin/plugins/discourse-vetter/api/preset.json", params: { preset: "aggressive" }
      expect(response.status).to eq(200)
      json = response.parsed_body
      expect(json["preset"]).to eq("aggressive")
      expect(json["presets"]["current"]["vetter_abuseipdb_review_score"]).to eq(2)
      expect(SiteSetting.vetter_stopforumspam_silence_confidence).to eq(40)
      expect(UserHistory.where(subject: "vetter_preset").count).to eq(1)
    end

    it "refuses custom and unknown names" do
      sign_in(admin)
      put "/admin/plugins/discourse-vetter/api/preset.json", params: { preset: "custom" }
      expect(response.status).to eq(400)
      put "/admin/plugins/discourse-vetter/api/preset.json", params: { preset: "nope" }
      expect(response.status).to eq(400)
    end
  end

  describe "#test" do
    before { sign_in(admin) }

    it "runs the checks without recording anything" do
      stub_request(:get, %r{https://api\.abuseipdb\.com/api/v2/check}).to_return(
        status: 200,
        body: { data: { abuseConfidenceScore: 80, totalReports: 5 } }.to_json,
      )
      post "/admin/plugins/discourse-vetter/api/test.json", params: { ip: "203.0.113.9" }
      expect(response.status).to eq(200)
      json = response.parsed_body
      expect(json["tier"]).to eq("silence")
      expect(json["abuseipdb_score"]).to eq(80)
      expect(json["matches"].first["source"]).to eq("AbuseIPDB")
      expect(DiscourseVetter::Check.count).to eq(0)
    end

    it "does not look up private IPs" do
      post "/admin/plugins/discourse-vetter/api/test.json", params: { ip: "192.168.1.5" }
      expect(response.parsed_body["note"]).to eq("private")
      expect(response.parsed_body["tier"]).to be_nil
    end

    it "checks an email on its own" do
      SiteSetting.vetter_stopforumspam_enabled = true
      stub_request(:get, %r{https://api\.stopforumspam\.org/api}).to_return(
        status: 200,
        body: { success: 1, emailhash: { appears: 1, frequency: 9, confidence: 90 } }.to_json,
      )
      post "/admin/plugins/discourse-vetter/api/test.json", params: { email: "x@example.com" }
      json = response.parsed_body
      expect(json["tier"]).to eq("silence")
      expect(json["email"]).to eq(true)
      expect(a_request(:get, %r{api\.abuseipdb\.com})).not_to have_been_made
    end

    it "does not look up allowlisted IPs" do
      SiteSetting.vetter_ip_allowlist = "203.0.113.0/24"
      post "/admin/plugins/discourse-vetter/api/test.json", params: { ip: "203.0.113.9" }
      expect(response.parsed_body["note"]).to eq("allowlisted")
      expect(a_request(:get, %r{api\.abuseipdb\.com})).not_to have_been_made
    end

    it "rejects invalid input" do
      post "/admin/plugins/discourse-vetter/api/test.json", params: { ip: "nope" }
      expect(response.status).to eq(400)
      post "/admin/plugins/discourse-vetter/api/test.json", params: {}
      expect(response.status).to eq(400)
    end
  end
end
