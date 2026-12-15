# frozen_string_literal: true

module ::DiscourseVetter
  # JSON for the Sign-ups and Status tabs. Admins only.
  class AdminController < ::Admin::AdminController
    requires_plugin ::DiscourseVetter::PLUGIN_NAME

    PAGE_SIZE = 50
    FILTERS = %w[all flagged review silence waiting].freeze

    # GET /admin/plugins/discourse-vetter/api/checks.json?filter=flagged&offset=0
    def checks
      filter = FILTERS.include?(params[:filter]) ? params[:filter] : "all"
      offset = params[:offset].to_i.clamp(0, 100_000)

      scope = scope_for(filter)
      username = params[:username].to_s.strip.presence
      scope = scope.where("LOWER(username) = ?", username.downcase) if username
      total = scope.count
      rows = scope.order(created_at: :desc, id: :desc).offset(offset).limit(PAGE_SIZE).to_a
      states = states_for(rows)

      render json: {
               filter: filter,
               username: username,
               total: total,
               offset: offset,
               page_size: PAGE_SIZE,
               counts: FILTERS.to_h { |f| [f, scope_for(f).count] },
               thresholds: {
                 review: SiteSetting.vetter_abuseipdb_review_score,
                 silence: SiteSetting.vetter_abuseipdb_silence_score,
               },
               checks:
                 rows.map do |c|
                   {
                     id: c.id,
                     created_at: c.created_at,
                     user_id: states[:existing].include?(c.user_id) ? c.user_id : nil,
                     username: c.username,
                     ip_address: c.ip_address&.to_s,
                     tier: c.tier,
                     outcome: c.outcome,
                     matches: c.matches.to_s.split(" | "),
                     findings: c.findings,
                     sources: c.sources,
                     abuseipdb_score: c.abuseipdb_score,
                     abuseipdb_reports: c.abuseipdb_reports,
                     abuseipdb_last_reported_at: c.abuseipdb_last_reported_at,
                     abuseipdb_categories: c.abuseipdb_categories,
                     usage_type: c.usage_type,
                     isp: c.isp,
                     country_code: c.country_code,
                     dry_run: c.dry_run,
                     state: states[:by_check][c.id],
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
               preset: SiteSetting.vetter_preset,
               presets: presets_summary,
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
               reports: reports_summary,
               outcomes: review_outcomes,
               blocked_ips: {
                 count:
                   ScreenedIpAddress.where(action_type: ScreenedIpAddress.actions[:block]).count,
                 expire_days: SiteSetting.max_age_unmatched_ips,
                 roll_up: SiteSetting.min_ban_entries_for_roll_up,
               },
               cloudflare: {
                 enabled: CloudflareSync.enabled?,
                 requested: SiteSetting.vetter_cloudflare_sync,
                 configured: CloudflareSync.configured?,
                 list_name: SiteSetting.vetter_cloudflare_list_name,
                 last: CloudflareSync.status,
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

    private

    # "waiting" = flagged, the account still exists, and its review item is pending.
    def scope_for(filter)
      scope = Check.all
      case filter
      when "flagged"
        scope.flagged
      when "review", "silence"
        scope.where(tier: filter)
      when "waiting"
        scope.flagged.where(
          user_id: ReviewableUser.where(status: :pending, target_type: "User").select(:target_id),
        )
      else
        scope
      end
    end

    # What happened after each check: review decision (and by whom), deleted,
    # IP blocked, reported to AbuseIPDB. Worked out when the page loads.
    def states_for(rows)
      user_ids = rows.map(&:user_id).compact.uniq
      existing = User.where(id: user_ids).pluck(:id).to_set

      reviewables =
        ReviewableUser
          .where(target_type: "User", target_id: user_ids)
          .order(:id)
          .pluck(:target_id, :id, :status)
          .to_h { |uid, id, status| [uid, { id: id, status: status }] }

      deciders =
        ReviewableHistory
          .where(
            reviewable_id: reviewables.values.map { |r| r[:id] },
            reviewable_history_type: ReviewableHistory.types[:transitioned],
          )
          .order(:id)
          .pluck(:reviewable_id, :created_by_id)
          .to_h
      names = User.where(id: deciders.values.uniq).pluck(:id, :username).to_h

      ips = rows.filter_map { |c| c.ip_address&.to_s }.uniq
      blocked =
        ScreenedIpAddress
          .where(action_type: ScreenedIpAddress.actions[:block], ip_address: ips)
          .pluck(:ip_address)
          .map(&:to_s)
          .to_set
      reported = reported_ips
      sfs_reported = reported_ips("vetter_sfs_report")

      by_check =
        rows.to_h do |c|
          r = reviewables[c.user_id]
          ip = c.ip_address&.to_s
          [
            c.id,
            {
              review_status: r && r[:status].to_s,
              reviewable_id: r && r[:id],
              decided_by: r && names[deciders[r[:id]]],
              deleted: c.user_id.present? && !existing.include?(c.user_id),
              blocked: ip.present? && blocked.include?(ip),
              reported: ip.present? && reported.include?(ip),
              sfs_reported: ip.present? && sfs_reported.include?(ip),
            },
          ]
        end

      { existing: existing, by_check: by_check }
    end

    # Current values of the preset settings, and what each preset would set.
    def presets_summary
      current = Presets::SETTINGS.to_h { |name| [name, SiteSetting.public_send(name)] }
      { current: current, choices: Presets::VALUES }
    end

    def report_logs(type = "vetter_report")
      UserHistory.where(action: UserHistory.actions[:custom_staff], custom_type: type)
    end

    def reported_ips(type = "vetter_report")
      report_logs(type)
        .where("created_at > ?", Check::RETENTION.ago)
        .pluck(:details)
        .filter_map { |d| d.to_s[/^ip: (\S+)/, 1] }
        .to_set
    end

    def reports_summary
      logs = report_logs
      {
        today: logs.where("created_at > ?", Time.zone.now.beginning_of_day).count,
        last_7_days: logs.where("created_at > ?", 7.days.ago).count,
        total: logs.count,
        recent:
          logs
            .order(id: :desc)
            .limit(10)
            .pluck(:created_at, :details)
            .map { |at, d| { at: at, ip: d.to_s[/^ip: (\S+)/, 1] } },
        stopforumspam: {
          enabled: Sources::StopForumSpam.reporting_enabled?,
          last_7_days: report_logs("vetter_sfs_report").where("created_at > ?", 7.days.ago).count,
          total: report_logs("vetter_sfs_report").count,
        },
      }
    end

    OUTCOME_DAYS = 30
    OUTCOME_MIN_DECIDED = 20

    # What staff did with flagged sign-ups (live mode only) over the last 30
    # days, and one piece of advice on the thresholds. Many approvals mean
    # the settings flag too many real members; almost none mean they could
    # probably be stricter.
    def review_outcomes
      rows = Check.flagged.where(dry_run: false).where("created_at > ?", OUTCOME_DAYS.days.ago).to_a
      states = states_for(rows)[:by_check]
      counts = {
        flagged: rows.size,
        approved: 0,
        removed: 0,
        waiting: 0,
        other: 0,
        silenced_approved: 0,
      }
      rows.each do |c|
        s = states[c.id] || {}
        if s[:review_status] == "approved"
          counts[:approved] += 1
          counts[:silenced_approved] += 1 if c.tier == "silence"
        elsif s[:review_status] == "rejected" || s[:deleted]
          counts[:removed] += 1
        elsif s[:review_status] == "pending"
          counts[:waiting] += 1
        else
          # No review item, or it was ignored: counted, but not a decision.
          counts[:other] += 1
        end
      end
      counts.merge(days: OUTCOME_DAYS, advice: outcome_advice(counts))
    end

    def outcome_advice(counts)
      decided = counts[:approved] + counts[:removed]
      return "too_few" if decided < OUTCOME_MIN_DECIDED
      return "silence_strict" if counts[:silenced_approved].positive?
      if counts[:approved] * 2 >= decided
        return SiteSetting.vetter_preset == "aggressive" ? "loosen_preset" : "loosen_thresholds"
      end
      if counts[:approved] * 10 <= decided && SiteSetting.vetter_preset != "aggressive"
        return "tighten"
      end
      "balanced"
    end

    # Lists downloaded before 0.5.0 have no status record yet: show their size.
    def list_status(url)
      status = Sources::Blocklists.status(url)
      return status.symbolize_keys if status

      ranges = Sources::Blocklists.ranges_for(url)
      ranges ? { entries: ranges[4].size + ranges[6].size, earlier: true } : {}
    end

    public

    # POST /admin/plugins/discourse-vetter/api/cloudflare/sync.json
    # Runs in the background; "Sync now" also lifts the mass-removal brake.
    def cloudflare_sync
      raise Discourse::InvalidAccess.new unless CloudflareSync.enabled?

      Jobs.enqueue(:vetter_cloudflare_sync, manual: true)
      StaffActionLogger.new(current_user).log_custom("vetter_cloudflare_sync", {})
      render json: success_json
    end

    # POST /admin/plugins/discourse-vetter/api/cloudflare/clear.json
    # Removes this forum's items from the list. Only while sync is off,
    # otherwise the next sync would add them straight back.
    def cloudflare_clear
      raise Discourse::InvalidAccess.new unless CloudflareSync.configured?
      raise Discourse::InvalidAccess.new if SiteSetting.vetter_cloudflare_sync

      Jobs.enqueue(:vetter_cloudflare_sync, clear: true)
      StaffActionLogger.new(current_user).log_custom("vetter_cloudflare_clear", {})
      render json: success_json
    end

    # PUT /admin/plugins/discourse-vetter/api/preset.json  preset=aggressive
    # Same as changing vetter_preset on the Settings tab.
    def preset
      name = params.require(:preset).to_s
      raise Discourse::InvalidParameters.new(:preset) unless Presets::VALUES.key?(name)

      previous = SiteSetting.vetter_preset
      SiteSetting.vetter_preset = name
      StaffActionLogger.new(current_user).log_site_setting_change("vetter_preset", previous, name)
      render json: { preset: SiteSetting.vetter_preset, presets: presets_summary }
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
        (
          if ip || email
            Vetter.run(ip: ip, email: email)
          else
            Vetter::Result.new(matches: [], abuseipdb: nil)
          end
        )

      render json: {
               ip: ip_param.presence,
               email: email.present?,
               note: note,
               tier: vetted.tier,
               abuseipdb_score: vetted.abuseipdb_score,
               abuseipdb_reports: vetted.abuseipdb&.total_reports,
               abuseipdb_last_reported_at: vetted.abuseipdb&.last_reported_at,
               abuseipdb_categories: vetted.abuseipdb&.categories&.join(", "),
               findings: vetted.matches.map(&:as_finding),
               sources: vetted.sources,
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
