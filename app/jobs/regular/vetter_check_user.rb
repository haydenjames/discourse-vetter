# frozen_string_literal: true

module ::Jobs
  class VetterCheckUser < ::Jobs::Base
    sidekiq_options retry: false

    def execute(args)
      return unless SiteSetting.vetter_enabled

      user = User.find_by(id: args[:user_id])
      return if user.nil? || user.staff? || user.bot? || user.staged?
      return if SiteSetting.vetter_skip_invited_users && InvitedUser.exists?(user_id: user.id)

      ip = ::DiscourseVetter::IpFilter.normalize(user.registration_ip_address || user.ip_address)
      ip_ok = ::DiscourseVetter::IpFilter.checkable?(ip)

      vetted = ::DiscourseVetter::Vetter.run(ip: ip_ok ? ip : nil, email: user.email)
      matches = vetted.matches
      tier = vetted.tier

      user.custom_fields[
        "vetter_abuseipdb_score"
      ] = vetted.abuseipdb_score if vetted.abuseipdb_score
      user.custom_fields["vetter_checked_at"] = Time.zone.now.iso8601
      user.custom_fields["vetter_matches"] = matches.map(&:to_s).join(" | ").presence
      user.save_custom_fields

      outcome =
        if tier.nil?
          "clean"
        elsif SiteSetting.vetter_dry_run
          "dry run: would #{tier == :silence ? "silence and queue for review" : "queue for review"}"
        elsif tier == :silence
          silenced = silence(user, matches.select(&:silence?))
          queue_for_review(user, :vetter_flagged, vetted)
          silenced ? "silenced and queued for review" : "queued for review (already silenced)"
        else
          queue_for_review(user, :vetter_screened, vetted)
          "queued for review"
        end

      record(user, ip, vetted, outcome)
      return if tier.nil?

      log(user, ip, matches, tier, outcome)
    end

    private

    # One row per vetted sign-up, for the Sign-ups tab.
    def record(user, ip, vetted, outcome)
      ::DiscourseVetter::Check.create!(
        user_id: user.id,
        username: user.username,
        ip_address: ip.presence,
        tier: vetted.tier&.to_s,
        outcome: outcome,
        matches: vetted.matches.map(&:to_s).join(" | ").presence,
        abuseipdb_score: vetted.abuseipdb_score,
        usage_type: vetted.abuseipdb&.usage_type&.truncate(100),
        isp: vetted.abuseipdb&.isp&.truncate(200),
        country_code: vetted.abuseipdb&.country_code&.truncate(10),
        abuseipdb_reports: vetted.abuseipdb&.total_reports,
        abuseipdb_last_reported_at: vetted.abuseipdb&.last_reported_at,
        abuseipdb_categories: vetted.abuseipdb&.categories&.join(", ")&.truncate(200).presence,
        findings: vetted.matches.map(&:as_finding).presence,
        sources: vetted.sources.presence,
        dry_run: SiteSetting.vetter_dry_run,
      )
    rescue StandardError => e
      Rails.logger.warn("[discourse-vetter] could not record check: #{e.class}: #{e.message}")
    end

    # Returns true if this job silenced the user, false if they already were.
    def silence(user, matches)
      return false if user.silenced?

      silenced =
        UserSilencer.silence(
          user,
          Discourse.system_user,
          message: :silenced_by_staff,
          reason:
            I18n.t(
              "discourse_vetter.silence_reason",
              sources: matches.map(&:source).uniq.join(", "),
            ),
          keep_posts: true,
        )
      if silenced
        # Lets approving the user in the review queue lift this silence again.
        user.custom_fields["vetter_silenced"] = true
        user.save_custom_fields
      end
      !!silenced
    end

    NOTE_PREFIX = "Vetter:"

    # The exact reasons, as a note on the review item, so moderators can
    # decide without leaving the review queue. Added once per review item.
    def add_note(reviewable, vetted)
      return if vetted.matches.empty?
      return if reviewable.reviewable_notes.where("content LIKE ?", "#{NOTE_PREFIX}%").exists?

      # "Sent to review: data center or hosting IP, and data center sign-ups are
      # set to be reviewed. · AbuseIPDB 0% from 0 reports · Hosting Akamai ·
      # Network: Data Center · Akamai Technologies, Inc. · DE"
      parts = []
      reasons = vetted.matches.filter_map(&:reason).uniq
      if reasons.any?
        action = vetted.tier == :silence ? "Silenced and sent to review" : "Sent to review"
        parts << "#{action}: #{reasons.join("; ")}."
      end
      abuse = vetted.abuseipdb
      if abuse
        line = "AbuseIPDB #{abuse.score}% from #{abuse.total_reports} reports"
        line += " (#{abuse.categories.join(", ")})" if abuse.categories.present?
        parts << line
      end
      vetted.matches.each do |m|
        next if m.label == "AbuseIPDB"
        parts << "#{m.label || m.source} #{m.short}".strip
      end
      if abuse
        network = [abuse.usage_type&.split("/")&.first, abuse.isp, abuse.country_code].compact_blank
        parts << "Network: #{network.join(" · ")}" if network.any?
      end

      ReviewableNote.create!(
        reviewable: reviewable,
        user: Discourse.system_user,
        content:
          "#{NOTE_PREFIX} #{parts.uniq.join(" · ")}".truncate(ReviewableNote::MAX_CONTENT_LENGTH),
      )
    rescue StandardError => e
      Rails.logger.warn("[discourse-vetter] could not add review note: #{e.class}: #{e.message}")
    end

    def log(user, ip, matches, tier, outcome)
      StaffActionLogger.new(Discourse.system_user).log_custom(
        "vetter_check",
        {
          username: user.username,
          ip: ip,
          tier: tier,
          outcome: outcome,
          matches: matches.map(&:to_s).join(" | "),
        },
      )
    end

    def queue_for_review(user, reason, vetted = nil)
      reviewable =
        ReviewableUser.needs_review!(
          target: user,
          created_by: Discourse.system_user,
          reviewable_by_moderator: true,
          payload: {
            username: user.username,
            name: user.name,
            email: user.email,
            website: user.user_profile&.website,
          },
        )

      # Always explain why, even when a review item already existed
      # (for example when "must approve users" is on).
      add_note(reviewable, vetted) if vetted

      already_scored = reviewable.reviewable_scores.exists?(reason: reason.to_s, status: :pending)
      return if already_scored

      reviewable.add_score(
        Discourse.system_user,
        ReviewableScore.types[:needs_approval],
        reason: reason,
        force_review: true,
      )
    end
  end
end
