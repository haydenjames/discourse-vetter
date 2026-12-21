# frozen_string_literal: true

RSpec.describe DiscourseVetter::Sources::VetterList do
  let(:list_url) { "https://vetter.sh/lists/vetter-all-7d.txt" }

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_blocklists_enabled = true
    SiteSetting.vetter_silence_blocklist_urls = ""
    SiteSetting.vetter_review_blocklist_urls = list_url
    Discourse.redis.keys("discourse-vetter:*").each { |k| Discourse.redis.del(k) }
    stub_request(:get, list_url).to_return(status: 200, body: "198.51.100.0/24\n203.0.113.7\n")
    DiscourseVetter::Sources::Blocklists.refresh_url!(list_url)
  end

  it "knows which URLs are Vetter lists" do
    expect(described_class.vetter_url?(list_url)).to eq(true)
    expect(described_class.vetter_url?("https://www.spamhaus.org/drop/drop_v4.json")).to eq(false)
    expect(described_class.vetter_url?("https://vetter.sh.example.com/x")).to eq(false)
  end

  it "flags a listed IP with the details from the lookup" do
    stub_request(:get, "https://vetter.sh/api/lookup?ip=198.51.100.20").to_return(
      status: 200,
      body: {
        ip: "198.51.100.20",
        listed: true,
        hits: 3682,
        categories: %w[wordpress waf bot],
        first_seen: "2026-12-19T15:00:00Z",
        last_seen: "2026-12-21T05:00:00Z",
      }.to_json,
    )

    source = described_class.new
    match = source.vet("198.51.100.20")

    expect(source.status).to eq("ok")
    expect(match.source).to eq("Vetter")
    expect(match.tier).to eq(:review)
    expect(match.reason).to eq("Vetter: seen attacking (wordpress, waf, bot)")
    expect(match.data[:hits]).to eq(3682)
    expect(match.as_finding[:link]).to eq("vetter")
  end

  it "caches the lookup" do
    stub =
      stub_request(:get, "https://vetter.sh/api/lookup?ip=203.0.113.7").to_return(
        status: 200,
        body: { listed: true, hits: 5, categories: ["ssh"] }.to_json,
      )
    described_class.new.vet("203.0.113.7")
    second = described_class.new
    second.vet("203.0.113.7")

    expect(stub).to have_been_requested.once
    expect(second.status).to eq("cached")
  end

  it "still flags a listed IP when the lookup fails" do
    stub_request(:get, %r{vetter\.sh/api/lookup}).to_raise(Net::OpenTimeout)

    match = described_class.new.vet("198.51.100.20")

    expect(match.reason).to eq("Vetter: seen attacking")
    expect(match.detail).to eq("listed")
  end

  it "makes no lookup for an IP that is not listed" do
    source = described_class.new

    expect(source.vet("192.0.2.1")).to be_nil
    expect(source.status).to eq("ok")
    expect(a_request(:get, %r{vetter\.sh/api/lookup})).not_to have_been_made
  end

  it "reports no_data before the list is downloaded" do
    Discourse.redis.keys("discourse-vetter:blocklist:*").each { |k| Discourse.redis.del(k) }
    DiscourseVetter::Sources::Blocklists.clear_cache!
    source = described_class.new

    expect(source.vet("198.51.100.20")).to be_nil
    expect(source.status).to eq("no_data")
  end

  it "checks IPv6 and IPv4-mapped addresses" do
    stub_request(:get, %r{vetter\.sh/lists/v6}).to_return(status: 200, body: "2001:db8::/32\n")
    SiteSetting.vetter_review_blocklist_urls = "https://vetter.sh/lists/v6.txt"
    DiscourseVetter::Sources::Blocklists.refresh_url!("https://vetter.sh/lists/v6.txt")
    stub_request(:get, %r{vetter\.sh/api/lookup}).to_return(
      status: 200,
      body: { listed: true }.to_json,
    )

    expect(described_class.new.vet("2001:db8::1")&.source).to eq("Vetter")

    SiteSetting.vetter_review_blocklist_urls = list_url
    described_class.new.vet("::ffff:198.51.100.20")
    expect(a_request(:get, "https://vetter.sh/api/lookup?ip=198.51.100.20")).to have_been_made
  end

  it "uses the silence tier when the list is in both settings" do
    SiteSetting.vetter_silence_blocklist_urls = list_url
    stub_request(:get, %r{vetter\.sh/api/lookup}).to_return(
      status: 200,
      body: { listed: true }.to_json,
    )

    expect(described_class.new.vet("198.51.100.20").tier).to eq(:silence)
  end

  it "runs after AbuseIPDB, and the generic IP list check skips Vetter lists" do
    stub_request(:get, %r{vetter\.sh/api/lookup}).to_return(
      status: 200,
      body: { listed: true, hits: 1 }.to_json,
    )

    result = DiscourseVetter::Vetter.run(ip: "198.51.100.20", email: nil)

    expect(result.matches.map(&:source)).to eq(["Vetter"])
    expect(result.sources["vetter"]).to eq("ok")
    expect(result.sources).not_to have_key("blocklists")
  end
end
