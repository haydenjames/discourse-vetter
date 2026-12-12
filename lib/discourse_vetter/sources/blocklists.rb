# frozen_string_literal: true

require "ipaddr"

module ::DiscourseVetter
  module Sources
    # Downloadable IP/CIDR blocklists (Spamhaus DROP, CrowdSec raw IP lists,
    # FireHOL, ...). Lists are downloaded once a day and stored in Redis as
    # numeric ranges, so sign-ups are checked locally with no API calls.
    class Blocklists
      TIMEOUT = 20
      MAX_BYTES = 20 * 1024 * 1024
      MAX_ENTRIES = 500_000
      # Keep a list for 3 days, so one failed daily download doesn't empty it.
      TTL = 3.days.to_i

      def self.enabled?
        SiteSetting.vetter_blocklists_enabled && urls.any?
      end

      def self.urls
        SiteSetting.vetter_blocklist_urls.split("|").map(&:strip).reject(&:blank?)
      end

      # Download every configured list. Returns { url => entry count or nil on failure }.
      def self.refresh!
        urls.to_h { |url| [url, refresh_url!(url)] }
      end

      def self.refresh_url!(url)
        response =
          Excon.get(
            url,
            connect_timeout: TIMEOUT,
            read_timeout: TIMEOUT,
            write_timeout: TIMEOUT,
            headers: {
              "User-Agent" => "discourse-vetter",
            },
          )

        unless response.status == 200
          Rails.logger.warn(
            "[discourse-vetter] blocklist #{safe(url)} returned HTTP #{response.status}",
          )
          return nil
        end
        if response.body.bytesize > MAX_BYTES
          Rails.logger.warn(
            "[discourse-vetter] blocklist #{safe(url)} is larger than 20 MB, skipped",
          )
          return nil
        end

        ranges = parse(response.body)
        Discourse.redis.setex(key(url), TTL, ranges.to_json)
        ranges.size
      rescue StandardError => e
        Rails.logger.warn(
          "[discourse-vetter] blocklist #{safe(url)} failed: #{e.class}: #{e.message}",
        )
        nil
      end

      # Accepts plain text (one IP/CIDR per line, ; or # comments) and
      # Spamhaus-style NDJSON ({"cidr": "..."} per line).
      def self.parse(body)
        ranges = []
        body.each_line do |line|
          break if ranges.size >= MAX_ENTRIES
          line = line.strip
          next if line.empty? || line.start_with?("#", ";", "//")

          token =
            if line.start_with?("{")
              begin
                obj = JSON.parse(line)
                obj["cidr"] || obj["ip"] || obj["ip_address"]
              rescue JSON::ParserError
                nil
              end
            else
              line.split(/[\s;,#]/, 2).first
            end
          next if token.blank?

          begin
            addr = IPAddr.new(token)
          rescue IPAddr::Error
            next
          end
          range = addr.to_range
          ranges << [addr.ipv4? ? 4 : 6, range.first.to_i, range.last.to_i]
        end
        ranges
      end

      # Returns a Match if the IP is on any downloaded list, nil otherwise.
      def vet(ip)
        addr = IPAddr.new(ip)
        family = addr.ipv4? ? 4 : 6
        value = addr.to_i

        self.class.urls.each do |url|
          raw = Discourse.redis.get(self.class.key(url))
          next if raw.blank?

          hit =
            JSON.parse(raw).find { |f, first, last| f == family && value >= first && value <= last }
          next unless hit

          return Match.new(source: "Blocklist", detail: "listed on #{self.class.safe(url)}")
        end
        nil
      rescue StandardError => e
        Rails.logger.warn("[discourse-vetter] blocklist check failed: #{e.class}: #{e.message}")
        nil
      end

      def self.key(url)
        "discourse-vetter:blocklist:#{Digest::SHA1.hexdigest(url)}"
      end

      # Hide credentials (e.g. CrowdSec raw list URLs with user:password@) in logs.
      def self.safe(url)
        url.to_s.sub(%r{\A([a-z][a-z0-9+.-]*://)[^/@]*@}i, '\1')
      end
    end
  end
end
