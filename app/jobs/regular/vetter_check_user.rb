# frozen_string_literal: true

module ::Jobs
  class VetterCheckUser < ::Jobs::Base
    sidekiq_options retry: false

    def execute(args)
      return unless SiteSetting.vetter_enabled

      user = User.find_by(id: args[:user_id])
      return if user.nil? || user.staff? || user.bot? || user.staged?
      return if SiteSetting.vetter_skip_invited_users && InvitedUser.exists?(user_id: user.id)

      ip = (user.registration_ip_address || user.ip_address).to_s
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

      action = SiteSetting.vetter_action
      log(user, ip, matches, action)

      case action
      when "review"
        queue_for_review(user)
      when "silence"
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
      end
    end

    private

    def log(user, ip, matches, action)
      StaffActionLogger.new(Discourse.system_user).log_custom(
        "vetter_check",
        {
          username: user.username,
          ip: ip,
          action: action,
          matches: matches.map(&:to_s).join(" | "),
        },
      )
    end

    def queue_for_review(user)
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

      if reviewable.created_new
        reviewable.add_score(
          Discourse.system_user,
          ReviewableScore.types[:needs_approval],
          reason: :vetter_flagged,
          force_review: true,
        )
      end
    end
  end
end
