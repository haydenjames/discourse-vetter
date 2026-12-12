# frozen_string_literal: true

module ::Jobs
  class AbuseipdbReportIp < ::Jobs::Base
    sidekiq_options retry: false

    def execute(args)
      return unless SiteSetting.abuseipdb_enabled && SiteSetting.abuseipdb_report_blocked_ips
      return if SiteSetting.abuseipdb_api_key.blank?

      ip = args[:ip].to_s
      return unless ::DiscourseAbuseipdb::IpFilter.checkable?(ip)

      categories =
        SiteSetting
          .abuseipdb_report_categories
          .split("|")
          .map(&:strip)
          .select { |c| c =~ /\A\d+\z/ }
      return if categories.empty?

      reported =
        ::DiscourseAbuseipdb::Client.new.report(
          ip,
          categories: categories,
          comment: SiteSetting.abuseipdb_report_comment.to_s.truncate(1024),
        )

      if reported
        StaffActionLogger.new(Discourse.system_user).log_custom(
          "abuseipdb_report",
          { ip: ip, categories: categories.join(",") },
        )
      end
    end
  end
end
