# frozen_string_literal: true

module ::DiscourseVetter
  module Sources
    # The forum's own memory: was this IP used by an account that staff
    # deleted recently? Uses Discourse's staff action log, so it also covers
    # deletions from before the plugin was installed. Automatic clean-ups by
    # the system (for example abandoned, unconfirmed accounts) don't count.
    class History
      # How the last check went: "ok" or "failed".
      attr_reader :status

      def self.enabled?
        SiteSetting.vetter_review_deleted_ips
      end

      def self.window
        SiteSetting.vetter_review_deleted_ips_days.days
      end

      # Returns a review-tier Match or nil. IPv4 must match exactly; IPv6
      # matches anywhere in the same /64, since one connection usually gets a
      # whole /64 and can rotate within it.
      def vet(ip)
        @status = "failed"
        addr = IPAddr.new(ip.to_s)
        addr = addr.native if addr.ipv6? && addr.ipv4_mapped?
        scope =
          UserHistory
            .where(action: UserHistory.actions[:delete_user])
            .where("acting_user_id > 0")
            .where("created_at > ?", self.class.window.ago)
            .order(id: :desc)
        row = addr.ipv4? ? same_ipv4(scope, addr) : same_64(scope, addr)
        @status = "ok"
        return nil if row.nil?

        username = row.details.to_s[/^username: (.+)$/, 1].presence || "an account"
        what = same_address?(row.ip_address, addr) ? "IP" : "IPv6 /64"
        Match.new(
          source: "History",
          tier: :review,
          label: "History",
          short: username,
          ip_related: true,
          reason: "same #{what} as #{username}, an account staff deleted",
          detail:
            "#{what} used by #{username}, deleted by staff on #{row.created_at.to_date.iso8601}",
        )
      rescue StandardError => e
        Rails.logger.warn("[discourse-vetter] history check failed: #{e.class}: #{e.message}")
        nil
      end

      private

      BATCH = 1000

      # Stored as text: also accept the IPv4-mapped IPv6 spelling.
      def same_ipv4(scope, addr)
        scope.where(ip_address: [addr.to_s, "::ffff:#{addr}"]).first
      end

      # UserHistory stores IPs as text, so IPv6 rows are compared in Ruby,
      # newest first, in batches, stopping at the first match. Only rows
      # inside the window with a colon in the address are read.
      def same_64(scope, addr)
        net = addr.mask(64)
        scope
          .unscope(:order)
          .where("ip_address LIKE ?", "%:%")
          .select(:id, :ip_address, :details, :created_at)
          .find_each(order: :desc, batch_size: BATCH) do |row|
            other = parse(row.ip_address)
            return row if other&.ipv6? && !other.ipv4_mapped? && net.include?(other)
          end
        nil
      end

      def same_address?(stored, addr)
        other = parse(stored)
        other = other.native if other&.ipv6? && other.ipv4_mapped?
        other == addr
      end

      def parse(text)
        IPAddr.new(text.to_s.strip)
      rescue IPAddr::Error
        nil
      end
    end
  end
end
