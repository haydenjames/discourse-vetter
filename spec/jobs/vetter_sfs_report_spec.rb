# frozen_string_literal: true

RSpec.describe "Reporting confirmed spammers to StopForumSpam" do
  fab!(:admin)
  fab!(:spammer) do
    Fabricate(
      :user,
      username: "spammy_mcspam",
      email: "spammer@example.com",
      ip_address: "203.0.113.60",
      registration_ip_address: "203.0.113.61",
    )
  end

  let(:add_url) { "https://www.stopforumspam.com/add" }

  before do
    SiteSetting.vetter_enabled = true
    SiteSetting.vetter_report_blocked_ips = false
    SiteSetting.vetter_report_stopforumspam = true
    SiteSetting.vetter_stopforumspam_api_key = "sfs-key"
    Jobs.run_immediately!
  end

  def delete_spammer(block_ip: true)
    UserDestroyer.new(admin).destroy(
      spammer,
      block_ip: block_ip,
      block_email: block_ip,
      context: "spec",
    )
  end

  it "sends username, email and IP once when staff delete and block" do
    stub =
      stub_request(:post, add_url).with(
        body:
          hash_including(
            "username" => "spammy_mcspam",
            "email" => "spammer@example.com",
            "api_key" => "sfs-key",
          ),
      ).to_return(status: 200, body: "")

    delete_spammer

    expect(stub).to have_been_requested.once
    log = UserHistory.find_by(custom_type: "vetter_sfs_report")
    expect(log.details).to include("username: spammy_mcspam")
    expect(log.details).not_to include("spammer@example.com")
    expect(Discourse.redis.get(Jobs::VetterReportIp.pending_key("203.0.113.60"))).to be_nil
  end

  it "sends nothing for a plain delete without blocking" do
    delete_spammer(block_ip: false)
    expect(a_request(:post, add_url)).not_to have_been_made
  end

  it "sends nothing when StopForumSpam reporting is off" do
    SiteSetting.vetter_report_stopforumspam = false
    delete_spammer
    expect(a_request(:post, add_url)).not_to have_been_made
  end

  it "sends nothing for a manual IP block with no deleted account" do
    ScreenedIpAddress.create!(
      ip_address: "198.51.100.99",
      action_type: ScreenedIpAddress.actions[:block],
    )
    expect(a_request(:post, add_url)).not_to have_been_made
  end

  it "does not log a report that StopForumSpam rejected" do
    stub_request(:post, add_url).to_return(status: 403, body: "<p>invalid api key</p>")
    delete_spammer
    expect(UserHistory.where(custom_type: "vetter_sfs_report")).to be_empty
  end
end
