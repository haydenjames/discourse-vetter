# frozen_string_literal: true

RSpec.describe DiscourseVetter::CloudflareSync do
  let(:base) { "https://api.cloudflare.com/client/v4/accounts/acc123/rules" }
  let(:own) { "discourse-vetter:#{Discourse.current_hostname}" }
  let(:sync) { described_class.new }
  let(:dirty) { described_class::DIRTY_KEY }

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_cloudflare_api_token = "cf-secret-token"
    SiteSetting.vetter_cloudflare_account_id = "acc123"
    SiteSetting.vetter_cloudflare_sync = true
    allow_any_instance_of(described_class).to receive(:pause)
    Discourse.redis.del(described_class::LOCK_KEY)
    Discourse.redis.del(described_class::STATUS_KEY)
  end

  def ok(result, extra = {})
    { status: 200, body: { success: true, result: result }.merge(extra).to_json }
  end

  def stub_lists(name: "vetter_blocked")
    stub_request(:get, "#{base}/lists").to_return(
      ok([{ "id" => "list1", "name" => name, "kind" => "ip" }]),
    )
  end

  # pages: one array of items per page; cursors chain them together.
  def stub_items(*pages)
    pages = [[]] if pages.empty?
    pages.each_with_index do |items, i|
      query = { "per_page" => "500" }
      query["cursor"] = "c#{i}" if i > 0
      after = i < pages.size - 1 ? "c#{i + 1}" : nil
      stub_request(:get, "#{base}/lists/list1/items").with(query: query).to_return(
        ok(items, result_info: { cursors: { after: after }.compact }),
      )
    end
  end

  def stub_writes(status: "completed")
    stub_request(:get, "#{base}/lists/bulk_operations/op1").to_return(
      ok({ "id" => "op1", "status" => status, "error" => "bad item" }),
    )
    {
      add:
        stub_request(:post, "#{base}/lists/list1/items").to_return(ok({ "operation_id" => "op1" })),
      delete:
        stub_request(:delete, "#{base}/lists/list1/items").to_return(
          ok({ "operation_id" => "op1" }),
        ),
    }
  end

  def item(ip, comment = own, id: "id-#{ip}")
    { "id" => id, "ip" => ip, "comment" => comment }
  end

  def block(ip, created_at: Time.zone.now, last_match_at: nil)
    ScreenedIpAddress.create!(
      ip_address: ip,
      action_type: ScreenedIpAddress.actions[:block],
      created_at: created_at,
      last_match_at: last_match_at,
    )
  end

  def run(manual: false)
    Discourse.redis.set(dirty, "1")
    sync.run(manual: manual)
  end

  describe ".canonical" do
    it "gives one form for every spelling of an address" do
      expect(described_class.canonical("198.51.100.7")).to eq("198.51.100.7")
      expect(described_class.canonical("198.51.100.7/32")).to eq("198.51.100.7")
      expect(described_class.canonical("198.51.100.0/24")).to eq("198.51.100.0/24")
      expect(described_class.canonical("2001:DB8:0:0:0:0:0:1")).to eq("2001:db8::1")
      expect(described_class.canonical("2001:db8::1/128")).to eq("2001:db8::1")
      expect(described_class.canonical("::ffff:198.51.100.7")).to eq("198.51.100.7")
      expect(described_class.canonical("nonsense")).to be_nil
    end
  end

  describe ".acceptable?" do
    it "rejects reserved, overlapping and too-wide ranges" do
      %w[10.1.2.3 192.168.0.0/24 100.64.0.1 127.0.0.1 ::1 fe80::1 8.0.0.0/7 2000::/11].each do |ip|
        expect(described_class.acceptable?(IPAddr.new(ip))).to eq(false), ip
      end
      %w[198.51.100.7 203.0.113.0/24 2001:db8::1 8.0.0.0/8].each do |ip|
        expect(described_class.acceptable?(IPAddr.new(ip))).to eq(true), ip
      end
    end
  end

  it "does nothing when turned off" do
    SiteSetting.vetter_cloudflare_sync = false
    expect(run).to eq(:disabled)
    expect(a_request(:any, /cloudflare/)).not_to have_been_made
  end

  it "adds missing IPs with this forum's comment, and a second sync writes nothing" do
    block("198.51.100.7")
    block("2001:db8::1")
    stub_lists
    stub_items([])
    writes = stub_writes

    expect(run).to include(added: 2, removed: 0, items: 2)
    expect(
      a_request(:post, "#{base}/lists/list1/items").with do |req|
        body = JSON.parse(req.body)
        body.map { |i| i["ip"] }.sort == %w[198.51.100.7 2001:db8::1] &&
          body.all? { |i| i["comment"] == own }
      end,
    ).to have_been_made.once
    expect(writes[:delete]).not_to have_been_requested

    WebMock.reset!
    stub_lists
    # Cloudflare may spell them differently; still the same addresses.
    stub_items([item("198.51.100.7/32"), item("2001:DB8::1")])
    writes = stub_writes
    expect(run).to include(added: 0, removed: 0)
    expect(writes[:add]).not_to have_been_requested
    expect(writes[:delete]).not_to have_been_requested
  end

  it "removes only this forum's stale items, and leaves other forums' items alone" do
    block("198.51.100.7")
    stub_lists
    stub_items(
      [
        item("198.51.100.7", "discourse-vetter:other.example.com"),
        item("198.51.100.8", own, id: "stale"),
        item("198.51.100.9", "discourse-vetter:other.example.com", id: "theirs"),
      ],
    )
    writes = stub_writes

    expect(run).to include(added: 0, removed: 1)
    expect(writes[:add]).not_to have_been_requested
    expect(
      a_request(:delete, "#{base}/lists/list1/items").with(
        body: { items: [{ id: "stale" }] }.to_json,
      ),
    ).to have_been_made.once
  end

  it "reads every page and refuses a list with entries Vetter didn't add" do
    block("198.51.100.7")
    stub_lists
    stub_items([item("198.51.100.8")], [item("198.51.100.9", "office VPN")])
    writes = stub_writes

    expect(run).to eq(:error)
    expect(writes[:add]).not_to have_been_requested
    expect(writes[:delete]).not_to have_been_requested
    expect(described_class.status["error"]).to include("entries Vetter didn't add")
  end

  it "explains a missing list" do
    stub_request(:get, "#{base}/lists").to_return(ok([]))
    expect(run).to eq(:error)
    expect(described_class.status["error"]).to include("No IP list called 'vetter_blocked'")
  end

  describe "which IPs go in" do
    it "uses the later of created and last matched for the age limit" do
      block("198.51.100.1", created_at: 89.days.ago)
      block("198.51.100.2", created_at: 91.days.ago)
      block("198.51.100.3", created_at: 200.days.ago, last_match_at: 10.days.ago)
      expect(sync.desired).to contain_exactly("198.51.100.1", "198.51.100.3")
    end

    it "keeps the newest first up to the limit" do
      SiteSetting.vetter_cloudflare_max_items = 2
      block("198.51.100.1", created_at: 3.days.ago)
      block("198.51.100.2", created_at: 1.day.ago)
      block("198.51.100.3", created_at: 2.days.ago)
      expect(sync.desired).to eq(%w[198.51.100.2 198.51.100.3])
    end

    it "skips allowlisted IPs, staff IPs and non-block entries, and keeps ranges" do
      SiteSetting.vetter_ip_allowlist = "198.51.100.0/28"
      Fabricate(:admin, ip_address: "203.0.113.50")
      Fabricate(:moderator, ip_address: nil)
      block("198.51.100.5")
      block("203.0.113.50")
      block("192.0.2.0/24")
      ScreenedIpAddress.create!(
        ip_address: "203.0.113.60",
        action_type: ScreenedIpAddress.actions[:do_nothing],
      )
      expect(sync.desired).to eq(["192.0.2.0/24"])
    end

    it "sends nothing at all if the set can't be built" do
      allow(sync).to receive(:desired).and_raise(ActiveRecord::StatementInvalid)
      expect(run).to eq(:error)
      expect(a_request(:any, /cloudflare/)).not_to have_been_made
    end
  end

  describe "mass-removal brake" do
    let(:stale) do
      (1..150).map { |i| item("198.51.#{100 + i / 200}.#{i % 200 + 1}", own, id: "s#{i}") }
    end

    it "pauses an automatic sync that would empty most of this forum's items" do
      stub_lists
      stub_items(stale)
      writes = stub_writes

      expect(run).to eq(:paused)
      expect(writes[:delete]).not_to have_been_requested
      status = described_class.status
      expect(status["notice"]).to include("would remove 150 of 150")
      expect(status["error"]).to be_nil
    end

    it "lets Sync now apply it" do
      stub_lists
      stub_items(stale)
      writes = stub_writes
      expect(run(manual: true)).to include(removed: 150)
      expect(writes[:delete]).to have_been_requested.once
    end
  end

  describe "talking to Cloudflare" do
    it "retries after a 429 and respects Retry-After" do
      block("198.51.100.7")
      stub_request(:get, "#{base}/lists").to_return(
        { status: 429, headers: { "Retry-After" => "5" }, body: "{}" },
        ok([{ "id" => "list1", "name" => "vetter_blocked", "kind" => "ip" }]),
      )
      stub_items([])
      stub_writes
      allow(sync).to receive(:pause)
      expect(run).to include(added: 1)
      expect(sync).to have_received(:pause).with(5)
    end

    it "records errors without the token" do
      stub_request(:get, "#{base}/lists").to_return(
        status: 403,
        body: { success: false, errors: [{ message: "Authentication error" }] }.to_json,
      )
      expect(run).to eq(:error)
      error = described_class.status["error"]
      expect(error).to eq("Cloudflare returned HTTP 403: Authentication error")
      expect(error).not_to include("cf-secret-token")
    end

    it "reports a failed list operation" do
      block("198.51.100.7")
      stub_lists
      stub_items([])
      stub_writes(status: "failed")
      expect(run).to eq(:error)
      expect(described_class.status["error"]).to include("failed: bad item")
    end

    it "adds before it removes, waiting for each operation" do
      block("198.51.100.7")
      stub_lists
      stub_items([item("198.51.100.8", own, id: "old")])
      stub_writes
      order = []
      allow(sync).to receive(:wait_for).and_wrap_original do |m, *args|
        order << :wait
        m.call(*args)
      end
      allow(sync).to receive(:request).and_wrap_original do |m, method, *args, **kw|
        order << method if %i[post delete].include?(method)
        m.call(method, *args, **kw)
      end
      run
      expect(order).to eq(%i[post wait delete wait])
    end
  end

  describe "one sync at a time" do
    it "steps aside while another sync holds the lock" do
      Discourse.redis.set(described_class::LOCK_KEY, "someone-else")
      expect(run).to eq(:busy)
      expect(a_request(:any, /cloudflare/)).not_to have_been_made
    end

    it "goes round again when a block arrives during a sync" do
      stub_lists
      stub_items([])
      stub_writes
      passes = 0
      allow(sync).to receive(:sync_once).and_wrap_original do |m, **kw|
        passes += 1
        Discourse.redis.set(dirty, "1") if passes == 1
        m.call(**kw)
      end
      run
      expect(passes).to eq(2)
      expect(Discourse.redis.get(described_class::LOCK_KEY)).to be_nil
    end
  end

  describe ".request!" do
    it "schedules one sync for a burst of blocks" do
      Discourse.redis.del(described_class::SCHEDULED_KEY)
      expect_enqueued_with(job: :vetter_cloudflare_sync) { described_class.request! }
      expect { 9.times { described_class.request! } }.not_to change {
        Jobs::VetterCloudflareSync.jobs.size
      }
      expect(Discourse.redis.get(dirty)).to eq("1")
    end

    it "is triggered when Delete spammer blocks the IP" do
      Discourse.redis.del(described_class::SCHEDULED_KEY)
      admin = Fabricate(:admin)
      spammer = Fabricate(:user, ip_address: "198.51.100.120")
      expect_enqueued_with(job: :vetter_cloudflare_sync) do
        UserDestroyer.new(admin).destroy(spammer, block_ip: true, context: "spec")
      end
      expect(ScreenedIpAddress.where(ip_address: "198.51.100.120").exists?).to eq(true)
    end

    it "is triggered when an unblock removes the IP" do
      entry = block("198.51.100.121")
      Discourse.redis.del(described_class::SCHEDULED_KEY)
      expect_enqueued_with(job: :vetter_cloudflare_sync) { entry.destroy! }
    end

    it "is triggered by new blocks but not by match counters" do
      Discourse.redis.del(described_class::SCHEDULED_KEY)
      entry = nil
      expect_enqueued_with(job: :vetter_cloudflare_sync) { entry = block("198.51.100.7") }

      Discourse.redis.del(described_class::SCHEDULED_KEY)
      expect { entry.update!(match_count: 5, last_match_at: Time.zone.now) }.not_to change {
        Jobs::VetterCloudflareSync.jobs.size
      }
    end
  end

  describe "#clear!" do
    it "removes only this forum's items" do
      stub_lists
      stub_items(
        [
          item("198.51.100.8", own, id: "mine"),
          item("198.51.100.9", "discourse-vetter:x.example", id: "theirs"),
        ],
      )
      stub_writes
      expect(sync.clear!).to eq(:cleared)
      expect(
        a_request(:delete, "#{base}/lists/list1/items").with(
          body: { items: [{ id: "mine" }] }.to_json,
        ),
      ).to have_been_made.once
      expect(described_class.status["cleared"]).to eq(1)
    end
  end

  it "never breaks Delete spammer when Cloudflare is down" do
    stub_request(:any, /cloudflare/).to_raise(Excon::Error::Socket.new(StandardError.new("down")))
    Jobs.run_immediately!
    admin = Fabricate(:admin)
    spammer = Fabricate(:user, ip_address: "198.51.100.77")
    expect {
      UserDestroyer.new(admin).destroy(spammer, block_ip: true, context: "spec")
    }.not_to raise_error
    expect(ScreenedIpAddress.where(ip_address: "198.51.100.77").exists?).to eq(true)
  end
end
