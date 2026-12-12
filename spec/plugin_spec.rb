# frozen_string_literal: true

RSpec.describe DiscourseVetter do
  before { SiteSetting.vetter_enabled = true }

  it "enqueues a check when a user is created" do
    expect_enqueued_with(job: :vetter_check_user) { Fabricate(:user) }
  end

  it "does not enqueue when the plugin is disabled" do
    SiteSetting.vetter_enabled = false
    expect_not_enqueued_with(job: :vetter_check_user) { Fabricate(:user) }
  end

  it "refreshes blocklists when the URL list changes" do
    SiteSetting.vetter_blocklists_enabled = true
    expect_enqueued_with(job: :vetter_refresh_blocklists) do
      SiteSetting.vetter_silence_blocklist_urls = "https://lists.example.com/a.txt"
    end
  end
end
