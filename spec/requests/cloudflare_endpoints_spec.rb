# frozen_string_literal: true

RSpec.describe "Vetter Cloudflare endpoints" do
  fab!(:admin)
  fab!(:moderator)

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_cloudflare_api_token = "cf-secret-token"
    SiteSetting.vetter_cloudflare_account_id = "acc123"
  end

  it "are admin only" do
    SiteSetting.vetter_cloudflare_sync = true
    sign_in(moderator)
    post "/admin/plugins/discourse-vetter/api/cloudflare/sync.json"
    expect(response.status).to eq(404)
  end

  it "Sync now queues a manual sync when sync is on" do
    SiteSetting.vetter_cloudflare_sync = true
    sign_in(admin)
    expect_enqueued_with(job: :vetter_cloudflare_sync, args: { manual: true }) do
      post "/admin/plugins/discourse-vetter/api/cloudflare/sync.json"
    end
    expect(response.status).to eq(200)
  end

  it "Sync now is refused when sync is off" do
    sign_in(admin)
    post "/admin/plugins/discourse-vetter/api/cloudflare/sync.json"
    expect(response.status).to eq(403)
  end

  it "Clear works only while sync is off" do
    sign_in(admin)
    SiteSetting.vetter_cloudflare_sync = true
    post "/admin/plugins/discourse-vetter/api/cloudflare/clear.json"
    expect(response.status).to eq(403)

    SiteSetting.vetter_cloudflare_sync = false
    expect_enqueued_with(job: :vetter_cloudflare_sync, args: { clear: true }) do
      post "/admin/plugins/discourse-vetter/api/cloudflare/clear.json"
    end
    expect(response.status).to eq(200)
  end

  it "shows the Cloudflare state on the Status tab without the token" do
    SiteSetting.vetter_cloudflare_sync = true
    Discourse.redis.set(
      DiscourseVetter::CloudflareSync::STATUS_KEY,
      { ok: true, items: 27, at: Time.zone.now.iso8601 }.to_json,
    )
    sign_in(admin)
    get "/admin/plugins/discourse-vetter/api/status.json"
    cf = response.parsed_body["cloudflare"]
    expect(cf["enabled"]).to eq(true)
    expect(cf["list_name"]).to eq("vetter_blocked")
    expect(cf["last"]["items"]).to eq(27)
    expect(response.body).not_to include("cf-secret-token")
  end
end
