# frozen_string_literal: true

module ::DiscourseVetter
  module Sources
    # The forum's own memory: was this IP used by an account that staff
    # deleted recently? Uses Discourse's staff action log, so it also covers
    # deletions from before the plugin was installed. Automatic clean-ups by
    # the system (for example abandoned, unconfirmed accounts) don't count.
    class History
      WINDOW = 180.days

      def self.enabled?
        SiteSetting.vetter_review_deleted_ips
      end

      # Returns a review-tier Match or nil.
      def vet(ip)
        row =
          UserHistory
            .where(action: UserHistory.actions[:delete_user], ip_address: ip.to_s)
            .where("acting_user_id > 0")
            .where("created_at > ?", WINDOW.ago)
            .order(id: :desc)
            .first
        return nil if row.nil?

        username = row.details.to_s[/^username: (.+)$/, 1].presence || "an account"
        Match.new(
          source: "History",
          tier: :review,
          label: "History",
          short: username,
          ip_related: true,
          detail: "IP used by #{username}, deleted by staff on #{row.created_at.to_date.iso8601}",
        )
      rescue StandardError => e
        Rails.logger.warn("[discourse-vetter] history check failed: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end
