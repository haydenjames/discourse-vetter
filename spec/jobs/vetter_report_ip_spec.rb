# frozen_string_literal: true

RSpec.describe Jobs::VetterReportIp do
  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_abuseipdb_api_key = "test-key"
    SiteSetting.vetter_report_blocked_ips = true
  end

  let(:report_url) { "https://api.abuseipdb.com/api/v2/report" }

  it "reports the IP with the configured categories and comment" do
    stub =
      stub_request(:post, report_url).with(
        body:
          hash_including(
            "ip" => "203.0.113.9",
            "categories" => "10,12",
            "comment" => "Forum spam account, blocked by staff.",
          ),
        headers: {
          "Key" => "test-key",
        },
      ).to_return(status: 200, body: { data: { ipAddress: "203.0.113.9" } }.to_json)

    described_class.new.execute(ip: "203.0.113.9")

    expect(stub).to have_been_requested
    expect(UserHistory.where(custom_type: "vetter_report").count).to eq(1)
  end

  it "does not log when AbuseIPDB rejects the report" do
    stub_request(:post, report_url).to_return(
      status: 403,
      body: { errors: [{ detail: "Account not verified" }] }.to_json,
    )
    expect { described_class.new.execute(ip: "203.0.113.9") }.not_to raise_error
    expect(UserHistory.where(custom_type: "vetter_report")).to be_empty
  end

  it "does nothing when reporting is off" do
    SiteSetting.vetter_report_blocked_ips = false
    described_class.new.execute(ip: "203.0.113.9")
    expect(a_request(:post, report_url)).not_to have_been_made
  end

  it "never reports allowlisted or private IPs" do
    SiteSetting.vetter_ip_allowlist = "203.0.113.9"
    described_class.new.execute(ip: "203.0.113.9")
    described_class.new.execute(ip: "10.0.0.5")
    expect(a_request(:post, report_url)).not_to have_been_made
  end

  describe "report comment" do
    fab!(:admin)

    before do
      DiscourseVetter::Check.create!(
        username: "spammer",
        ip_address: "203.0.113.9",
        tier: "review",
        outcome: "queued for review",
        abuseipdb_score: 21,
        findings: [
          { label: "AbuseIPDB", short: "Web Spam", tier: "review", ip_related: true },
          { label: "SFS email", short: "24× · 84%", tier: "silence", ip_related: false },
          { label: "SFS IP", short: "17× · 79%", tier: "silence", ip_related: true },
        ],
      )
    end

    def reject_with(reason)
      reviewable = Fabricate(:reviewable_user)
      reviewable.update_columns(reject_reason: reason)
      UserHistory.create!(
        action: UserHistory.actions[:delete_user],
        acting_user_id: admin.id,
        ip_address: "203.0.113.9",
        reviewable_id: reviewable.id,
      )
    end

    it "adds IP findings, but neither the email ones nor AbuseIPDB's own" do
      comment = described_class.comment_for("203.0.113.9")
      expect(comment).to eq(
        "Forum spam account, blocked by staff. Flagged at sign-up: SFS IP 17× · 79%.",
      )
    end

    it "adds no findings line when only AbuseIPDB flagged the IP" do
      DiscourseVetter::Check.where(ip_address: "203.0.113.9").update_all(
        findings: [
          { label: "AbuseIPDB", short: "Web Spam", tier: "review", ip_related: true },
          {
            source: "AbuseIPDB",
            label: "Hosting",
            short: "Vultr",
            tier: "review",
            ip_related: true,
          },
        ],
      )
      expect(described_class.comment_for("203.0.113.9")).to eq(
        "Forum spam account, blocked by staff.",
      )
    end

    it "leaves out the moderator note unless enabled" do
      reject_with("obvious bot")
      expect(described_class.comment_for("203.0.113.9")).not_to include("obvious bot")
    end

    it "adds a cleaned moderator note when enabled" do
      SiteSetting.vetter_report_include_reject_reason = true
      reject_with("bot from bob@example.com, see https://example.com/x and @alice")
      comment = described_class.comment_for("203.0.113.9")
      expect(comment).to include("Moderator note: bot from [email], see [link] and [user]")
      expect(comment).not_to include("example.com")
    end

    it "can leave out the findings" do
      SiteSetting.vetter_report_include_findings = false
      expect(described_class.comment_for("203.0.113.9")).to eq(
        "Forum spam account, blocked by staff.",
      )
    end
  end

  describe "screened IP hook" do
    it "enqueues a report when a single IP is blocked" do
      expect_enqueued_with(job: :vetter_report_ip, args: { ip: "198.51.100.7" }) do
        ScreenedIpAddress.create!(
          ip_address: "198.51.100.7",
          action_type: ScreenedIpAddress.actions[:block],
        )
      end
    end

    it "does not report ranges" do
      expect_not_enqueued_with(job: :vetter_report_ip) do
        ScreenedIpAddress.create!(
          ip_address: "198.51.100.0/24",
          action_type: ScreenedIpAddress.actions[:block],
        )
      end
    end

    it "does not report watched-only IPs" do
      expect_not_enqueued_with(job: :vetter_report_ip) do
        ScreenedIpAddress.create!(
          ip_address: "198.51.100.8",
          action_type: ScreenedIpAddress.actions[:do_nothing],
        )
      end
    end
  end
end
