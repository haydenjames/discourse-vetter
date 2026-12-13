# frozen_string_literal: true

module ::DiscourseVetter
  # JSON for the Sign-ups and Status tabs. Admins only.
  class AdminController < ::Admin::AdminController
    requires_plugin ::DiscourseVetter::PLUGIN_NAME

    PAGE_SIZE = 50
    FILTERS = %w[all flagged review silence].freeze

    # GET /admin/plugins/discourse-vetter/api/checks.json?filter=flagged&offset=0
    def checks
      filter = FILTERS.include?(params[:filter]) ? params[:filter] : "all"
      offset = params[:offset].to_i.clamp(0, 100_000)

      scope = Check.all
      scope = scope.flagged if filter == "flagged"
      scope = scope.where(tier: filter) if %w[review silence].include?(filter)

      total = scope.count
      rows = scope.order(created_at: :desc, id: :desc).offset(offset).limit(PAGE_SIZE).to_a

      user_ids = rows.map(&:user_id).compact.uniq
      existing = User.where(id: user_ids).pluck(:id).to_set
      reviewables =
        ReviewableUser
          .where(target_type: "User", target_id: user_ids)
          .pluck(:target_id, :id)
          .to_h

      render json: {
               filter: filter,
               total: total,
               offset: offset,
               page_size: PAGE_SIZE,
               checks:
                 rows.map do |c|
                   {
                     id: c.id,
                     created_at: c.created_at,
                     user_id: existing.include?(c.user_id) ? c.user_id : nil,
                     username: c.username,
                     ip_address: c.ip_address&.to_s,
                     tier: c.tier,
                     outcome: c.outcome,
                     matches: c.matches.to_s.split(" | "),
                     abuseipdb_score: c.abuseipdb_score,
                     usage_type: c.usage_type,
                     isp: c.isp,
                     country_code: c.country_code,
                     dry_run: c.dry_run,
                     reviewable_id: reviewables[c.user_id],
                   }
                 end,
             }
    end

    # GET /admin/plugins/discourse-vetter/api/status.json
    def status
      since = 7.days.ago
      render json: {
               enabled: SiteSetting.vetter_enabled,
               dry_run: SiteSetting.vetter_dry_run,
               last_7_days: {
                 checked: Check.where("created_at > ?", since).count,
                 review: Check.where("created_at > ?", since).where(tier: "review").count,
                 silence: Check.where("created_at > ?", since).where(tier: "silence").count,
               },
               abuseipdb: {
                 enabled: Sources::Abuseipdb.enabled?,
                 quota: Sources::Abuseipdb.quota,
               },
               stopforumspam: {
                 enabled: Sources::StopForumSpam.enabled?,
               },
               blocklists: {
                 enabled: SiteSetting.vetter_blocklists_enabled,
                 lists:
                   Sources::Blocklists.lists.map do |url, tier|
                     { url: Sources::Blocklists.safe(url), tier: tier }.merge(list_status(url))
                   end,
               },
             }
    end

    # Lists downloaded before 0.5.0 have no status record yet: show their size.
    def list_status(url)
      status = Sources::Blocklists.status(url)
      return status.symbolize_keys if status

      ranges = Sources::Blocklists.ranges_for(url)
      ranges ? { entries: ranges[4].size + ranges[6].size, earlier: true } : {}
    end

    # POST /admin/plugins/discourse-vetter/api/test.json  ip=... email=...
    # Runs the same checks as a sign-up, without recording or acting on anything.
    # AbuseIPDB lookups count towards the daily quota.
    def test
      RateLimiter.new(current_user, "vetter-test", 30, 1.minute).performed!

      ip_param = params[:ip].to_s.strip
      email = params[:email].to_s.strip.presence

      ip = nil
      note = nil
      if ip_param.present?
        addr = IpFilter.parse(ip_param)
        raise Discourse::InvalidParameters.new(:ip) if addr.nil?

        if IpFilter.allowlisted?(addr)
          note = "allowlisted"
        elsif !IpFilter.checkable?(addr.to_s)
          note = "private"
        else
          ip = addr.to_s
        end
      end
      raise Discourse::InvalidParameters.new(:ip) if ip_param.blank? && email.blank?

      vetted =
        ip || email ? Vetter.run(ip: ip, email: email) : Vetter::Result.new(matches: [], abuseipdb: nil)

      render json: {
               ip: ip_param.presence,
               email: email.present?,
               note: note,
               tier: vetted.tier,
               abuseipdb_score: vetted.abuseipdb_score,
               usage_type: vetted.abuseipdb&.usage_type,
               isp: vetted.abuseipdb&.isp,
               country_code: vetted.abuseipdb&.country_code,
               matches:
                 vetted.matches.map { |m| { source: m.source, tier: m.tier, detail: m.detail } },
               dry_run: SiteSetting.vetter_dry_run,
             }
    end
  end
end
