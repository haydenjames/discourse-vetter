# frozen_string_literal: true

module ::Jobs
  class VetterReportIp < ::Jobs::Base
    sidekiq_options retry: false

    def execute(args)
      return unless SiteSetting.vetter_enabled && SiteSetting.vetter_abuseipdb_report_blocked_ips
      return if SiteSetting.vetter_abuseipdb_api_key.blank?

      ip = args[:ip].to_s
      return unless ::DiscourseVetter::IpFilter.checkable?(ip)

      categories =
        SiteSetting
          .vetter_abuseipdb_report_categories
          .split("|")
          .map(&:strip)
          .select { |c| c =~ /\A\d+\z/ }
      return if categories.empty?

      reported =
        ::DiscourseVetter::Sources::Abuseipdb.new.report(
          ip,
          categories: categories,
          comment: SiteSetting.vetter_abuseipdb_report_comment.to_s.truncate(1024),
        )

      if reported
        StaffActionLogger.new(Discourse.system_user).log_custom(
          "vetter_report",
          { ip: ip, categories: categories.join(",") },
        )
      end
    end
  end
end
