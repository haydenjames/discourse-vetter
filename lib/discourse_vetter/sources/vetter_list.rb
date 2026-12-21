# frozen_string_literal: true

module ::DiscourseVetter
  module Sources
    # The Vetter IP list (https://vetter.sh): addresses seen attacking real
    # servers and websites. Listed or not comes from the downloaded copy, like
    # any IP list, so it works even if vetter.sh is unreachable. For a listed
    # IP, the public lookup adds how often it was seen, what it did and when.
    class VetterList
      LOOKUP_URL = "https://vetter.sh/api/lookup"
      TIMEOUT = 5
      CACHE_TTL = 6.hours.to_i
      MAX_CATEGORIES = 4

      Details =
        Struct.new(:hits, :categories, :first_seen, :last_seen, keyword_init: true) do
          def as_json(*)
            {
              hits: hits,
              categories: categories.presence,
              first_seen: first_seen,
              last_seen: last_seen,
            }.compact
          end
        end

      def self.vetter_url?(url)
        host =
          begin
            URI.parse(url.to_s).host.to_s.downcase
          rescue URI::InvalidURIError
            ""
          end
        host == "vetter.sh" || host.end_with?(".vetter.sh")
      end

      # The configured Vetter lists, block tier first: { url => :silence | :review }.
      def self.lists
        Blocklists.lists.select { |url, _| vetter_url?(url) }
      end

      def self.enabled?
        SiteSetting.vetter_blocklists_enabled && lists.any?
      end

      # How the check went: "ok", "cached" (details from cache), "no_data" (no
      # Vetter list downloaded yet) or "failed".
      attr_reader :status

      # Returns a Match if the IP is on a downloaded Vetter list, nil otherwise.
      def vet(ip)
        @status = "failed"
        loaded = false
        listed_tier = nil

        self.class.lists.each do |url, tier|
          next unless Blocklists.ranges_for(url)
          loaded = true
          if Blocklists.contains?(url, ip)
            listed_tier = tier
            break
          end
        end

        unless loaded
          @status = "no_data"
          return nil
        end
        @status = "ok"
        return nil unless listed_tier

        details = lookup(ip)
        build_match(listed_tier, details)
      rescue StandardError => e
        Rails.logger.warn("[discourse-vetter] Vetter list check failed: #{e.class}: #{e.message}")
        @status = "failed"
        nil
      end

      private

      def build_match(tier, details)
        categories = Array(details&.categories).first(MAX_CATEGORIES)
        seen = categories.any? ? " (#{categories.join(", ")})" : ""
        parts = []
        if details&.hits.to_i.positive?
          parts << "seen #{ActiveSupport::NumberHelper.number_to_delimited(details.hits)} times"
        end
        parts << categories.join(", ") if categories.any?
        if details&.last_seen.present?
          seen_at =
            begin
              Time.zone.parse(details.last_seen.to_s)&.utc&.strftime("%Y-%m-%d %H:%M UTC")
            rescue ArgumentError
              nil
            end
          parts << "last seen #{seen_at}" if seen_at
        end

        Match.new(
          source: "Vetter",
          tier: tier,
          label: "Vetter",
          short: categories.first(2).join(", ").presence || "listed",
          link: "vetter",
          ip_related: true,
          reason: "Vetter: seen attacking#{seen}",
          detail: parts.any? ? parts.join(" · ") : "listed",
          data: details&.as_json,
        )
      end

      # Details for a listed IP from vetter.sh, cached. Fails open: nil when
      # the lookup is unavailable, and the IP still counts as listed.
      def lookup(ip)
        # One form per address, so the cache and the API see the same key.
        addr = IPAddr.new(ip.to_s)
        addr = addr.native if addr.ipv6? && addr.ipv4_mapped?
        ip = addr.to_s

        cached = read_cache(ip)
        if cached
          @status = "cached"
          return cached
        end

        response = Http.request(:get, LOOKUP_URL, query: { ip: ip }, timeout: TIMEOUT)
        return nil unless response.status == 200

        data = JSON.parse(response.body)
        return nil unless data["listed"]

        details =
          Details.new(
            hits: data["hits"].to_i,
            categories: Array(data["categories"]).map(&:to_s).first(MAX_CATEGORIES),
            first_seen: data["first_seen"].presence,
            last_seen: data["last_seen"].presence,
          )
        write_cache(ip, details)
        details
      rescue StandardError => e
        Rails.logger.warn(
          "[discourse-vetter] Vetter lookup failed for #{ip}: #{e.class}: #{e.message}",
        )
        nil
      end

      def cache_key(ip)
        "discourse-vetter:vetter-lookup:#{ip}"
      end

      def read_cache(ip)
        raw = Discourse.redis.get(cache_key(ip))
        return nil if raw.blank?
        Details.new(**JSON.parse(raw).symbolize_keys.slice(*Details.members))
      rescue StandardError
        nil
      end

      def write_cache(ip, details)
        Discourse.redis.setex(cache_key(ip), CACHE_TTL, details.as_json.to_json)
      rescue StandardError
        nil
      end
    end
  end
end
