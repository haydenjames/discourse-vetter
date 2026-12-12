# frozen_string_literal: true

RSpec.describe Jobs::VetterReportIp do
  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_abuseipdb_api_key = "test-key"
    SiteSetting.vetter_abuseipdb_report_blocked_ips = true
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
    SiteSetting.vetter_abuseipdb_report_blocked_ips = false
    described_class.new.execute(ip: "203.0.113.9")
    expect(a_request(:post, report_url)).not_to have_been_made
  end

  it "never reports allowlisted or private IPs" do
    SiteSetting.vetter_ip_allowlist = "203.0.113.9"
    described_class.new.execute(ip: "203.0.113.9")
    described_class.new.execute(ip: "10.0.0.5")
    expect(a_request(:post, report_url)).not_to have_been_made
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
