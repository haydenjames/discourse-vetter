# frozen_string_literal: true

RSpec.describe DiscourseVetter::Sources::Blocklists do
  describe ".parse" do
    it "reads plain text with comments" do
      ranges = described_class.parse("# header\n; note\n1.2.3.0/24 ; SBL1\n5.6.7.8\n\nnot-an-ip\n")
      expect(ranges.size).to eq(2)
    end

    it "reads Spamhaus NDJSON" do
      body = <<~NDJSON
        {"cidr":"1.10.16.0/20","sblid":"SBL256894","rir":"apnic"}
        {"cidr":"2001:db8::/32","sblid":"SBL1","rir":"ripencc"}
        {"type":"metadata","timestamp":1700000000}
      NDJSON
      ranges = described_class.parse(body)
      expect(ranges.map(&:first)).to eq([4, 6])
    end
  end

  describe "refresh and match" do
    before do
      SiteSetting.vetter_enabled = true
      SiteSetting.vetter_blocklists_enabled = true
      SiteSetting.vetter_blocklist_urls = "https://user:secret@lists.example.com/raw"
    end

    it "matches IPv4 and IPv6 entries" do
      stub_request(:get, "https://lists.example.com/raw").to_return(
        status: 200,
        body: "198.51.100.0/24\n2001:db8::/32\n",
      )
      expect(described_class.refresh!.values).to eq([2])
      expect(described_class.new.vet("198.51.100.42")).to be_present
      expect(described_class.new.vet("2001:db8::1")).to be_present
      expect(described_class.new.vet("192.0.2.1")).to be_nil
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
  end
end
