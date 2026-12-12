# frozen_string_literal: true

# name: discourse-vetter
# about: Vets new sign-ups against AbuseIPDB, StopForumSpam and IP blocklists, and can report blocked spammer IPs to AbuseIPDB.
# version: 0.3.0
# authors: Hayden James
# url: https://github.com/haydenjames/discourse-vetter
# required_version: 2026.7.0

enabled_site_setting :vetter_enabled

module ::DiscourseVetter
  PLUGIN_NAME = "discourse-vetter"
end

after_initialize do
  require_relative "lib/discourse_vetter/ip_filter"
  require_relative "lib/discourse_vetter/match"
  require_relative "lib/discourse_vetter/sources/abuseipdb"
  require_relative "lib/discourse_vetter/sources/stop_forum_spam"
  require_relative "lib/discourse_vetter/sources/blocklists"
  require_relative "app/jobs/regular/vetter_check_user"
  require_relative "app/jobs/regular/vetter_report_ip"
  require_relative "app/jobs/regular/vetter_refresh_blocklists"
  require_relative "app/jobs/scheduled/vetter_refresh_blocklists_daily"

  register_user_custom_field_type("vetter_abuseipdb_score", :integer)
  register_user_custom_field_type("vetter_matches", :string)
  register_user_custom_field_type("vetter_checked_at", :string)
  register_user_custom_field_type("vetter_silenced", :boolean)

  # In "review" mode flagged users are silenced until a moderator decides.
  # Approving them in the review queue lifts the silence the plugin added.
  on(:user_approved) do |user|
    next unless user.custom_fields["vetter_silenced"]

    UserSilencer.unsilence(user, Discourse.system_user) if user.silenced?
    user.custom_fields.delete("vetter_silenced")
    user.save_custom_fields(true)
  end

  # Vet every new sign-up in the background, so registration is never slowed down.
  on(:user_created) do |user|
    next unless SiteSetting.vetter_enabled

    Jobs.enqueue(:vetter_check_user, user_id: user.id)
  end

  # "Delete spammer" (and manual IP blocks) create a blocked screened IP. Report it.
  add_model_callback(:screened_ip_address, :after_create_commit) do
    next unless SiteSetting.vetter_enabled && SiteSetting.vetter_abuseipdb_report_blocked_ips
    next if SiteSetting.vetter_abuseipdb_api_key.blank?
    next unless action_type == ScreenedIpAddress.actions[:block]

    # ip_address is an IPAddr; ranges (e.g. /24) are never reported, only single addresses.
    addr = ip_address
    next if addr.blank?
    next unless addr.ipv4? ? addr.prefix == 32 : addr.prefix == 128

    Jobs.enqueue(:vetter_report_ip, ip: addr.to_s)
  end

  # Download blocklists right away when the list of URLs changes.
  on(:site_setting_changed) do |name, _old, _new|
    watched = %w[vetter_blocklist_urls vetter_screen_blocklist_urls vetter_blocklists_enabled]
    next if watched.exclude?(name.to_s)
    next unless SiteSetting.vetter_enabled && SiteSetting.vetter_blocklists_enabled

    Jobs.enqueue(:vetter_refresh_blocklists)
  end

  add_to_serializer(:admin_detailed_user, :vetter_matches) do
    object.custom_fields["vetter_matches"]
  end
end
