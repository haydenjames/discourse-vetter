# frozen_string_literal: true

RSpec.describe DiscourseVetter::Sources::Blocklists do
  before { described_class.clear_cache! }

  describe ".parse" do
    it "reads plain text with ;, # and // comments" do
      ranges =
        described_class.parse("# header\n; note\n// c\n1.2.3.0/24 ; SBL1\n5.6.7.8\n\nnot-an-ip\n")
      expect(ranges.size).to eq(2)
    end

    it "reads Spamhaus NDJSON and other JSON keys" do
      body = <<~NDJSON
        {"cidr":"1.10.16.0/20","sblid":"SBL256894","rir":"apnic"}
        {"cidr":"2001:db8::/32","sblid":"SBL1","rir":"ripencc"}
        {"ip":"9.9.9.9"}
        {"ip_address":"8.8.4.4"}
        {"broken json
        {"type":"metadata","timestamp":1700000000}
      NDJSON
      ranges = described_class.parse(body)
      expect(ranges.map(&:first)).to eq([4, 6, 4, 4])
    end
  end

  describe ".merge" do
    it "merges overlapping and adjacent ranges and sorts them" do
      ranges = described_class.parse("10.0.0.0/24\n10.0.1.0/24\n10.0.0.128/25\n9.0.0.1\n")
      merged = described_class.merge(ranges)
      expect(merged[4].size).to eq(2)
      expect(merged[4].first).to eq([IPAddr.new("9.0.0.1").to_i, IPAddr.new("9.0.0.1").to_i])
    end
  end

  describe ".safe" do
    it "hides credentials and query strings" do
      expect(described_class.safe("https://u:p@lists.example.com/raw?token=abc#x")).to eq(
        "https://lists.example.com/raw",
      )
    end
  end

  describe "refresh and match" do
    before do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_silence_blocklist_urls = "https://user:secret@lists.example.com/raw"
    end

    it "matches IPv4 and IPv6 entries" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 200,
        body: "198.51.100.0/24\n2001:db8::/32\n",
      )
      expect(described_class.refresh!.values).to eq([2])
      expect(described_class.new.vet("198.51.100.42")).to be_present
      expect(described_class.new.vet("198.51.100.0")).to be_present
      expect(described_class.new.vet("198.51.100.255")).to be_present
      expect(described_class.new.vet("198.51.101.0")).to be_nil
      expect(described_class.new.vet("2001:db8::1")).to be_present
      expect(described_class.new.vet("::ffff:198.51.100.9")).to be_present
      expect(described_class.new.vet("192.0.2.1")).to be_nil
    end

    it "sends URL credentials as HTTP Basic auth (CrowdSec raw IP lists)" do
      stub =
        stub_request(:get, "https://lists.example.com/raw").with(
          basic_auth: %w[user secret],
        ).to_return(status: 200, body: "198.51.100.0/24\n")
      expect(described_class.refresh!.values).to eq([1])
      expect(stub).to have_been_requested
    end

    it "keeps the previous copy when rate limited (HTTP 429)" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        { status: 200, body: "198.51.100.0/24\n" },
        { status: 429 },
      )
      described_class.refresh!
      expect(described_class.refresh!.values).to eq([nil])
      expect(described_class.new.vet("198.51.100.1")).to be_present
    end

    it "records the last download and keeps it after a failure" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        { status: 200, body: "198.51.100.0/24\n192.0.2.1\n" },
        { status: 429 },
      )
      url = described_class.urls.first
      described_class.refresh!
      expect(described_class.status(url)).to include("entries" => 2, "error" => nil)
      downloaded_at = described_class.status(url)["downloaded_at"]

      described_class.refresh!
      status = described_class.status(url)
      expect(status["error"]).to eq("returned HTTP 429")
      expect(status["entries"]).to eq(2)
      expect(status["downloaded_at"]).to eq(downloaded_at)
    end

    it "never shows credentials in match details" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 200,
        body: "198.51.100.0/24\n",
      )
      described_class.refresh!
      expect(described_class.new.vet("198.51.100.1").detail).not_to include("secret")
    end

    it "keeps the previous list when a download fails" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        { status: 200, body: "198.51.100.0/24\n" },
        { status: 503 },
      )
      described_class.refresh!
      described_class.refresh!
      expect(described_class.new.vet("198.51.100.1")).to be_present
    end

    it "picks up a refreshed list despite the in-memory cache" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        { status: 200, body: "198.51.100.0/24\n" },
        { status: 200, body: "192.0.2.0/24\n" },
      )
      described_class.refresh!
      expect(described_class.new.vet("198.51.100.1")).to be_present
      described_class.refresh!
      expect(described_class.new.vet("198.51.100.1")).to be_nil
      expect(described_class.new.vet("192.0.2.1")).to be_present
    end

    it "refuses lists larger than 20 MB" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 200,
        body: "198.51.100.0/24\n" * 5,
      )
      stub_const(described_class, "MAX_BYTES", 10) do
        expect(described_class.refresh!.values).to eq([nil])
      end
    end

    it "refuses non-http URLs" do
      SiteSetting.vetter_silence_blocklist_urls = "file:///etc/passwd"
      expect(described_class.refresh!.values).to eq([nil])
    end

    it "refuses URLs that resolve to internal addresses" do
      SiteSetting.vetter_silence_blocklist_urls = "http://metadata.internal/list"
      FinalDestination::SSRFDetector.stubs(:lookup_and_filter_ips).raises(
        FinalDestination::SSRFDetector::DisallowedIpError,
        "disallowed",
      )
      expect(described_class.refresh!.values).to eq([nil])
      expect(a_request(:get, "http://metadata.internal/list")).not_to have_been_made
    end
  end

  describe "tiers" do
    before do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_silence_blocklist_urls = "https://lists.example.com/drop"
      SiteSetting.vetter_review_blocklist_urls = "https://lists.example.com/broad"
      stub_request(:get, "https://lists.example.com/drop").to_return(
        status: 200,
        body: "198.51.100.0/24\n",
      )
      stub_request(:get, "https://lists.example.com/broad").to_return(
        status: 200,
        body: "198.51.100.0/24\n192.0.2.0/24\n",
      )
      described_class.refresh!
    end

    it "prefers the block tier when an IP is on both kinds of list" do
      expect(described_class.new.vet("198.51.100.1").tier).to eq(:silence)
    end

    it "uses the screen tier for IPs only on screen-tier lists" do
      expect(described_class.new.vet("192.0.2.1").tier).to eq(:review)
    end
  end

  describe "jobs" do
    it "only refreshes when the plugin and blocklists are enabled" do
      described_class.expects(:refresh!).never
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = false
      Jobs::VetterRefreshBlocklistsDaily.new.execute({})
      Jobs::VetterRefreshBlocklists.new.execute({})
    end

    it "refreshes daily when enabled" do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      described_class.expects(:refresh!).once
      Jobs::VetterRefreshBlocklistsDaily.new.execute({})
    end
  end
end
