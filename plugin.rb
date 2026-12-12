# frozen_string_literal: true

# name: discourse-abuseipdb
# about: Checks new sign-ups against AbuseIPDB and can report blocked spammer IPs back to AbuseIPDB.
# version: 0.1.0
# authors: Hayden James
# url: https://github.com/haydenjames/discourse-abuseipdb
# required_version: 2.7.0

enabled_site_setting :abuseipdb_enabled

module ::DiscourseAbuseipdb
  PLUGIN_NAME = "discourse-abuseipdb"
end

after_initialize do
  require_relative "lib/discourse_abuseipdb/client"
  require_relative "lib/discourse_abuseipdb/ip_filter"
  require_relative "app/jobs/regular/abuseipdb_check_user"
  require_relative "app/jobs/regular/abuseipdb_report_ip"

  register_user_custom_field_type("abuseipdb_score", :integer)
  register_user_custom_field_type("abuseipdb_total_reports", :integer)
  register_user_custom_field_type("abuseipdb_checked_at", :string)

  # Check every new sign-up in the background, so registration is never slowed down.
  on(:user_created) do |user|
    next unless SiteSetting.abuseipdb_enabled && SiteSetting.abuseipdb_check_signups
    next if SiteSetting.abuseipdb_api_key.blank?

    Jobs.enqueue(:abuseipdb_check_user, user_id: user.id)
  end

  # "Delete spammer" (and manual IP blocks) create a blocked screened IP. Report it.
  add_model_callback(:screened_ip_address, :after_create_commit) do
    next unless SiteSetting.abuseipdb_enabled && SiteSetting.abuseipdb_report_blocked_ips
    next if SiteSetting.abuseipdb_api_key.blank?
    next unless action_type == ScreenedIpAddress.actions[:block]

    # ip_address is an IPAddr; ranges (e.g. /24) are never reported, only single addresses.
    addr = ip_address
    next if addr.blank?
    next unless addr.ipv4? ? addr.prefix == 32 : addr.prefix == 128

    Jobs.enqueue(:abuseipdb_report_ip, ip: addr.to_s)
  end

  add_to_serializer(:admin_detailed_user, :abuseipdb_score) do
    object.custom_fields["abuseipdb_score"]
  end
end
