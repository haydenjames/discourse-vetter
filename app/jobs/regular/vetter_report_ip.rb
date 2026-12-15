# frozen_string_literal: true

module ::Jobs
  class VetterReportIp < ::Jobs::Base
    sidekiq_options retry: false

    # Report comments are public on AbuseIPDB, so anything taken from the
    # forum is cleaned first and the whole comment is capped at their limit.
    MAX_COMMENT = 1024
    MAX_NOTE = 300

    def execute(args)
      return unless SiteSetting.vetter_enabled

      ip = args[:ip].to_s
      return unless ::DiscourseVetter::IpFilter.checkable?(ip)

      report_abuseipdb(ip) if self.class.abuseipdb_enabled?
      report_stopforumspam(ip) if ::DiscourseVetter::Sources::StopForumSpam.reporting_enabled?
    end

    def self.abuseipdb_enabled?
      SiteSetting.vetter_report_blocked_ips && SiteSetting.vetter_abuseipdb_api_key.present?
    end

    # Key under which a deleted account's details wait for the StopForumSpam
    # report (see the User before_destroy hook in plugin.rb). Kept in Redis
    # for a few minutes only; never written to the database or logs.
    def self.pending_key(ip)
      "discourse-vetter:sfs-pending:#{ip}"
    end

    private

    def report_abuseipdb(ip)
      categories =
        SiteSetting
          .vetter_report_categories
          .split("|")
          .map(&:strip)
          .select { |c| c =~ /\A\d+\z/ }
      return if categories.empty?

      reported =
        ::DiscourseVetter::Sources::Abuseipdb.new.report(
          ip,
          categories: categories,
          comment: self.class.comment_for(ip),
        )

      if reported
        StaffActionLogger.new(Discourse.system_user).log_custom(
          "vetter_report",
          { ip: ip, categories: categories.join(",") },
        )
      end
    end

    # Only for accounts staff deleted with their IP blocked (Delete spammer,
    # Reject → Delete and block): StopForumSpam needs the username and email,
    # which are only known for those. Sent once per account.
    def report_stopforumspam(ip)
      raw = Discourse.redis.get(self.class.pending_key(ip))
      return if raw.blank?

      pending = JSON.parse(raw)
      Array(pending["ips"]).each { |each_ip| Discourse.redis.del(self.class.pending_key(each_ip)) }
      return if pending["username"].blank? || pending["email"].blank?

      reported =
        ::DiscourseVetter::Sources::StopForumSpam.new.report(
          username: pending["username"],
          email: pending["email"],
          ip: ip,
          evidence: self.class.comment_for(ip),
        )

      if reported
        StaffActionLogger.new(Discourse.system_user).log_custom(
          "vetter_sfs_report",
          { ip: ip, username: pending["username"] },
        )
      end
    end

    public

    def self.comment_for(ip)
      parts = [SiteSetting.vetter_report_comment.to_s.strip]
      parts << findings_for(ip) if SiteSetting.vetter_report_include_findings
      parts << note_for(ip) if SiteSetting.vetter_report_include_reject_reason
      parts.compact_blank.join(" ").truncate(MAX_COMMENT)
    end

    # "Flagged at sign-up: SFS IP 17× · 79%, Spamhaus DROP." Only matches about
    # the IP, never the ones about the email address. AbuseIPDB's own findings
    # (its score, the hosting flag) are left out: its report page already
    # shows them, so they would only repeat AbuseIPDB back to itself.
    ABUSEIPDB_LABELS = %w[AbuseIPDB Hosting].freeze

    def self.findings_for(ip)
      check =
        ::DiscourseVetter::Check
          .where(ip_address: ip)
          .where.not(tier: nil)
          .where("created_at > ?", 30.days.ago)
          .order(id: :desc)
          .first
      return nil if check.nil? || check.findings.blank?

      items =
        check.findings.filter_map do |f|
          next unless f["ip_related"]
          next if f["source"] == "AbuseIPDB" || ABUSEIPDB_LABELS.include?(f["label"])
          "#{f["label"]} #{f["short"]}"
        end
      items.any? ? "Flagged at sign-up: #{items.uniq.join(", ")}." : nil
    end

    # The reason a moderator typed when rejecting the account in the review
    # queue (Reject → Delete and block), cleaned of personal details.
    def self.note_for(ip)
      deletion =
        UserHistory
          .where(action: UserHistory.actions[:delete_user], ip_address: ip)
          .where.not(reviewable_id: nil)
          .where("created_at > ?", 1.hour.ago)
          .order(id: :desc)
          .first
      note = Reviewable.find_by(id: deletion&.reviewable_id)&.reject_reason
      note = clean(note)
      note.present? ? "Moderator note: #{note}" : nil
    end

    def self.clean(text)
      text
        .to_s
        .gsub(/[\w.+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/, "[email]")
        .gsub(%r{https?://\S+|www\.\S+}i, "[link]")
        .gsub(/(?<![\w\]])@[\w.-]+/, "[user]")
        .squish
        .truncate(MAX_NOTE)
    end
  end
end
