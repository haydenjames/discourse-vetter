# frozen_string_literal: true

module ::Jobs
  class AbuseipdbCheckUser < ::Jobs::Base
    sidekiq_options retry: false

    def execute(args)
      return unless SiteSetting.abuseipdb_enabled && SiteSetting.abuseipdb_check_signups
      return if SiteSetting.abuseipdb_api_key.blank?

      user = User.find_by(id: args[:user_id])
      return if user.nil? || user.staff? || user.bot? || user.staged?
      return if SiteSetting.abuseipdb_skip_invited_users && invited?(user)

      ip = (user.registration_ip_address || user.ip_address).to_s
      return unless ::DiscourseAbuseipdb::IpFilter.checkable?(ip)

      result = ::DiscourseAbuseipdb::Client.new.check(ip)
      return if result.nil? # AbuseIPDB unavailable or over quota: fail open.

      user.custom_fields["abuseipdb_score"] = result.score
      user.custom_fields["abuseipdb_total_reports"] = result.total_reports
      user.custom_fields["abuseipdb_checked_at"] = Time.zone.now.iso8601
      user.save_custom_fields

      return if result.is_whitelisted
      return if result.score < SiteSetting.abuseipdb_score_threshold

      action = SiteSetting.abuseipdb_action
      log(user, result, action)

      case action
      when "review"
        queue_for_review(user)
      when "silence"
        UserSilencer.silence(
          user,
          Discourse.system_user,
          message: :silenced_by_staff,
          reason: I18n.t("discourse_abuseipdb.silence_reason", score: result.score),
          keep_posts: true,
        )
      end
    end

    private

    def invited?(user)
      InvitedUser.exists?(user_id: user.id)
    end

    def log(user, result, action)
      StaffActionLogger.new(Discourse.system_user).log_custom(
        "abuseipdb_check",
        {
          username: user.username,
          ip: result.ip,
          score: result.score,
          total_reports: result.total_reports,
          usage_type: result.usage_type,
          isp: result.isp,
          country: result.country_code,
          action: action,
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
          reason: :abuseipdb_high_score,
          force_review: true,
        )
      end
    end
  end
end
