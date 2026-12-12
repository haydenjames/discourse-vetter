# frozen_string_literal: true

RSpec.describe DiscourseAbuseipdb do
  before do
    SiteSetting.abuseipdb_enabled = true
    SiteSetting.abuseipdb_api_key = "test-key"
  end

  it "enqueues a check when a user is created" do
    expect_enqueued_with(job: :abuseipdb_check_user) { Fabricate(:user) }
  end

  it "does not enqueue without an API key" do
    SiteSetting.abuseipdb_api_key = ""
    expect_not_enqueued_with(job: :abuseipdb_check_user) { Fabricate(:user) }
  end

  it "does not enqueue when sign-up checks are off" do
    SiteSetting.abuseipdb_check_signups = false
    expect_not_enqueued_with(job: :abuseipdb_check_user) { Fabricate(:user) }
  end
end
