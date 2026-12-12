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

      matches = []

      if ip_ok && ::DiscourseVetter::Sources::Abuseipdb.enabled?
        source = ::DiscourseVetter::Sources::Abuseipdb.new
        result = source.check(ip)
        user.custom_fields["vetter_abuseipdb_score"] = result.score if result
        match = source.match_for(result)
        matches << match if match
      end

      if ::DiscourseVetter::Sources::StopForumSpam.enabled?
        matches.concat(
          ::DiscourseVetter::Sources::StopForumSpam.new.vet(
            ip: ip_ok ? ip : nil,
            email: user.email,
          ),
        )
      end

      if ip_ok && ::DiscourseVetter::Sources::Blocklists.enabled?
        match = ::DiscourseVetter::Sources::Blocklists.new.vet(ip)
        matches << match if match
      end

      user.custom_fields["vetter_checked_at"] = Time.zone.now.iso8601
      user.custom_fields["vetter_matches"] = matches.map(&:to_s).join(" | ").presence
      user.save_custom_fields

      return if matches.empty?

      tier = matches.any?(&:silence?) ? :silence : :review

      outcome =
        if SiteSetting.vetter_dry_run
          "dry run: would #{tier == :silence ? "silence and queue for review" : "queue for review"}"
        elsif tier == :silence
          silenced = silence(user, matches.select(&:silence?))
          queue_for_review(user, :vetter_flagged)
          silenced ? "silenced and queued for review" : "queued for review (already silenced)"
        else
          queue_for_review(user, :vetter_screened)
          "queued for review"
        end

      log(user, ip, matches, tier, outcome)
    end

    private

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

    def queue_for_review(user, reason)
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
