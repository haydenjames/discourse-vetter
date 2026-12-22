# frozen_string_literal: true

# name: discourse-vetter
# about: (Beta) Vets new sign-ups against AbuseIPDB, StopForumSpam and IP blocklists, and reports confirmed spammers to AbuseIPDB and StopForumSpam.
# version: 0.17.1
# authors: Hayden James
# url: https://github.com/haydenjames/discourse-vetter
# required_version: 2026.7.0

enabled_site_setting :vetter_enabled

# Settings are grouped into tabs on the plugin's admin page.
%w[
  vetter_abuseipdb
  vetter_stopforumspam
  vetter_blocklists
  vetter_reporting
  vetter_cloudflare
].each { |area| register_site_setting_area(area) }
add_admin_route "admin.vetter.title", "discourse-vetter", use_new_show_route: true
register_asset "stylesheets/vetter-admin.scss", :admin

module ::DiscourseVetter
  PLUGIN_NAME = "discourse-vetter"
end

after_initialize do
  require_relative "lib/discourse_vetter/http"
  require_relative "lib/discourse_vetter/ip_filter"
  require_relative "lib/discourse_vetter/match"
  require_relative "lib/discourse_vetter/presets"
  require_relative "lib/discourse_vetter/sources/abuseipdb"
  require_relative "lib/discourse_vetter/sources/stop_forum_spam"
  require_relative "lib/discourse_vetter/sources/blocklists"
  require_relative "lib/discourse_vetter/sources/vetter_list"
  require_relative "lib/discourse_vetter/sources/history"
  require_relative "lib/discourse_vetter/vetter"
  require_relative "lib/discourse_vetter/cloudflare_sync"
  require_relative "app/models/discourse_vetter/check"
  require_relative "app/controllers/discourse_vetter/admin_controller"
  require_relative "app/jobs/regular/vetter_check_user"
  require_relative "app/jobs/regular/vetter_report_ip"
  require_relative "app/jobs/regular/vetter_refresh_blocklists"
  require_relative "app/jobs/scheduled/vetter_refresh_blocklists_daily"
  require_relative "app/jobs/scheduled/vetter_cleanup_checks"
  require_relative "app/jobs/regular/vetter_cloudflare_sync"
  require_relative "app/jobs/scheduled/vetter_cloudflare_sync_daily"

  # Let the admin tabs load directly and survive a page refresh.
  Discourse::Application.routes.append do
    scope "/admin/plugins", constraints: AdminConstraint.new do
      get "/:plugin_id/:vetter_tab" => "admin/plugins#show",
          :constraints => {
            plugin_id: /discourse-vetter/,
            vetter_tab: /sign-ups|status|abuseipdb|stopforumspam|ip-lists|reporting|cloudflare/,
          },
          :format => false
    end

    scope "/admin/plugins/discourse-vetter/api",
          constraints: AdminConstraint.new,
          defaults: {
            format: :json,
          } do
      get "/checks" => "discourse_vetter/admin#checks"
      get "/status" => "discourse_vetter/admin#status"
      post "/test" => "discourse_vetter/admin#test"
      put "/preset" => "discourse_vetter/admin#preset"
      post "/cloudflare/sync" => "discourse_vetter/admin#cloudflare_sync"
      post "/cloudflare/clear" => "discourse_vetter/admin#cloudflare_clear"
    end
  end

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
    next unless SiteSetting.vetter_enabled
    unless Jobs::VetterReportIp.abuseipdb_enabled? ||
             ::DiscourseVetter::Sources::StopForumSpam.reporting_enabled?
      next
    end
    next unless action_type == ScreenedIpAddress.actions[:block]

    # ip_address is an IPAddr; ranges (e.g. /24) are never reported, only single addresses.
    addr = ip_address
    next if addr.blank?
    next unless addr.ipv4? ? addr.prefix == 32 : addr.prefix == 128

    # A short delay so the moderator's reject reason has been saved first.
    Jobs.enqueue_in(30.seconds, :vetter_report_ip, ip: addr.to_s)
  end

  # Cloudflare list: any change to a blocked IP (added, changed, unblocked,
  # expired) schedules one debounced sync. Roll-ups delete without callbacks,
  # but create the range entry, which triggers this too; the daily job is the
  # safety net for everything else.
  # Separate create/destroy callbacks on purpose: "Delete spammer" creates
  # the entry and bumps its match counter in the same transaction, and a
  # generic after_commit would only see that last update.
  add_model_callback(:screened_ip_address, :after_create_commit) do
    ::DiscourseVetter::CloudflareSync.request!
  end
  add_model_callback(:screened_ip_address, :after_destroy_commit) do
    ::DiscourseVetter::CloudflareSync.request!
  end
  # Match counters (updated on every blocked attempt) don't trigger a sync;
  # the daily job picks up their effect on the age limit.
  add_model_callback(:screened_ip_address, :after_update_commit) do
    if saved_change_to_action_type? || saved_change_to_ip_address?
      ::DiscourseVetter::CloudflareSync.request!
    end
  end

  # StopForumSpam reports need the username and email of the deleted account.
  # Hold them briefly (in Redis, 15 minutes) so the report job can send them
  # if staff block the IP as part of the deletion. Nothing is stored otherwise.
  # prepend: runs before Rails deletes the account's email records.
  add_model_callback(:user, :before_destroy, prepend: true) do
    next unless SiteSetting.vetter_enabled
    next unless ::DiscourseVetter::Sources::StopForumSpam.reporting_enabled?
    next if staff? || bot? || staged?

    ips = [ip_address, registration_ip_address].compact.map(&:to_s).uniq
    next if ips.empty? || email.blank?

    data = { username: username, email: email, ips: ips }.to_json
    ips.each do |ip|
      Discourse.redis.setex(Jobs::VetterReportIp.pending_key(ip), 15.minutes.to_i, data)
    end
  rescue StandardError => e
    Rails.logger.warn(
      "[discourse-vetter] could not hold StopForumSpam details: #{e.class}: #{e.message}",
    )
  end

  # Presets: choosing one fills in its settings; editing one of them manually
  # switches the preset to "custom".
  on(:site_setting_changed) do |name, _old, new_value|
    if name.to_s == "vetter_preset"
      ::DiscourseVetter::Presets.apply!(new_value) unless ::DiscourseVetter::Presets.applying?
    elsif ::DiscourseVetter::Presets::SETTINGS.include?(name.to_s)
      ::DiscourseVetter::Presets.setting_changed(name, new_value)
    end
  end

  # Sync right away (debounced) when Cloudflare sync is turned on or its list changes.
  on(:site_setting_changed) do |name, _old, _new|
    watched = %w[
      vetter_cloudflare_sync
      vetter_cloudflare_list_name
      vetter_cloudflare_max_age_days
      vetter_cloudflare_max_items
    ]
    next if watched.exclude?(name.to_s)

    ::DiscourseVetter::CloudflareSync.request!
  end

  # Download blocklists right away when the list of URLs changes.
  on(:site_setting_changed) do |name, old_value, new_value|
    watched = %w[
      vetter_silence_blocklist_urls
      vetter_review_blocklist_urls
      vetter_blocklists_enabled
    ]
    next if watched.exclude?(name.to_s)
    next unless SiteSetting.vetter_enabled && SiteSetting.vetter_blocklists_enabled

    # Download only what the change needs: newly added lists, or lists that are
    # due when blocklists are switched on. Re-downloading every list on each
    # edit would break limits such as CrowdSec's one pull per 24 hours.
    # A short delay lets Sidekiq see the new setting value first.
    if name.to_s == "vetter_blocklists_enabled"
      Jobs.enqueue_in(10.seconds, :vetter_refresh_blocklists)
    else
      split = ->(v) { v.to_s.split("|").map(&:strip).reject(&:blank?) }
      added = split.call(new_value) - split.call(old_value)
      if added.any?
        Jobs.enqueue_in(
          10.seconds,
          :vetter_refresh_blocklists,
          list_ids: added.map { |url| ::DiscourseVetter::Sources::Blocklists.url_id(url) },
        )
      end
    end
  end

  add_to_serializer(:admin_detailed_user, :vetter_matches) do
    object.custom_fields["vetter_matches"]
  end
end
