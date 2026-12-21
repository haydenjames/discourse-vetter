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
      # These tests use their own lists; 0.17.0 pre-fills the Vetter list.
      SiteSetting.vetter_review_blocklist_urls = ""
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
      expect(status["error"]).to start_with("rate limited by the list provider, next try after")
      expect(status["retry_at"]).to be_present
      expect(status["entries"]).to eq(2)
      expect(status["downloaded_at"]).to eq(downloaded_at)
    end

    it "waits as long as Retry-After says after a 429" do
      freeze_time Time.utc(2026, 12, 18, 12, 0, 0)
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 429,
        headers: {
          "Retry-After" => "7200",
        },
      )
      url = described_class.urls.first
      described_class.refresh!
      expect(Time.zone.parse(described_class.status(url)["retry_at"])).to eq_time(2.hours.from_now)
      expect(described_class.due?(url)).to eq(false)
      expect(described_class.due?(url, 2.hours.from_now + 1.second)).to eq(true)
    end

    it "backs off for 6 hours when a 429 has no Retry-After" do
      freeze_time Time.utc(2026, 12, 18, 12, 0, 0)
      stub_request(:get, "https://lists.example.com/raw").to_return(status: 429)
      url = described_class.urls.first
      described_class.refresh!
      expect(Time.zone.parse(described_class.status(url)["retry_at"])).to eq_time(6.hours.from_now)
    end

    it "downloads a list again only once it is due" do
      freeze_time
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 200,
        body: "198.51.100.0/24\n",
      )
      expect(described_class.refresh_due!.values).to eq([1])
      expect(described_class.refresh_due!).to eq({})
      expect(described_class.refresh_due!(now: 23.hours.from_now)).to eq({})
      expect(described_class.refresh_due!(now: 25.hours.from_now).values).to eq([1])
      expect(a_request(:get, "https://lists.example.com/raw")).to have_been_made.twice
    end

    it "does not retry while a rate limit is in effect" do
      freeze_time
      stub_request(:get, "https://lists.example.com/raw").to_return(
        { status: 429, headers: { "Retry-After" => "3600" } },
        { status: 200, body: "198.51.100.0/24\n" },
      )
      described_class.refresh_due!
      expect(described_class.refresh_due!(now: 30.minutes.from_now)).to eq({})
      expect(described_class.refresh_due!(now: 61.minutes.from_now).values).to eq([1])
    end

    it "does not download a re-added list again before it is due" do
      freeze_time
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 200,
        body: "198.51.100.0/24\n",
      )
      url = described_class.urls.first
      expect(described_class.refresh_due!(only: [url]).values).to eq([1])
      expect(described_class.refresh_due!(only: [url])).to eq({})
      expect(a_request(:get, "https://lists.example.com/raw")).to have_been_made.once
    end

    it "records addresses and merged ranges separately" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 200,
        body: "198.51.100.10\n198.51.100.11\n198.51.100.12\n203.0.113.5\n",
      )
      url = described_class.urls.first
      described_class.refresh_url!(url)
      status = described_class.status(url)
      expect(status["addresses"]).to eq(4)
      expect(status["entries"]).to eq(2)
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
      # These tests use their own lists; 0.17.0 pre-fills the Vetter list.
      SiteSetting.vetter_review_blocklist_urls = ""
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

    it "downloads the lists that are due on the scheduled run" do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      described_class.expects(:refresh_due!).once
      Jobs::VetterRefreshBlocklistsDaily.new.execute({})
    end

    it "downloads only the given lists when called with list ids" do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_silence_blocklist_urls =
        "https://lists.example.com/a|https://lists.example.com/b"
      described_class.expects(:refresh_due!).with(only: ["https://lists.example.com/b"]).once
      Jobs::VetterRefreshBlocklists.new.execute(
        list_ids: [described_class.url_id("https://lists.example.com/b")],
      )
    end

    it "does nothing when the lists it was given were removed meanwhile" do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      described_class.expects(:refresh_due!).never
      Jobs::VetterRefreshBlocklists.new.execute(list_ids: ["0000000000000000"])
    end

    it "queues only newly added lists when the list setting changes" do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_silence_blocklist_urls = "https://lists.example.com/a"
      Jobs.run_later!
      expect_enqueued_with(
        job: :vetter_refresh_blocklists,
        args: {
          list_ids: [described_class.url_id("https://lists.example.com/b")],
        },
      ) do
        SiteSetting.vetter_silence_blocklist_urls =
          "https://lists.example.com/a|https://lists.example.com/b"
      end
      expect_not_enqueued_with(job: :vetter_refresh_blocklists) do
        SiteSetting.vetter_silence_blocklist_urls = "https://lists.example.com/a"
      end
    end
  end
end
