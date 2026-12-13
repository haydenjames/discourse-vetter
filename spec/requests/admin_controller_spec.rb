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

    it "filters" do
      get "/admin/plugins/discourse-vetter/api/checks.json", params: { filter: "flagged" }
      expect(response.parsed_body["checks"].map { |c| c["username"] }).to eq(%w[gone])
      get "/admin/plugins/discourse-vetter/api/checks.json", params: { filter: "review" }
      expect(response.parsed_body["total"]).to eq(0)
    end

    it "links the review item" do
      reviewable = ReviewableUser.needs_review!(target: user, created_by: Discourse.system_user)
      get "/admin/plugins/discourse-vetter/api/checks.json"
      row = response.parsed_body["checks"].find { |c| c["username"] == user.username }
      expect(row["reviewable_id"]).to eq(reviewable.id)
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
