# frozen_string_literal: true

require "ipaddr"

module ::DiscourseVetter
  module Sources
    # Downloadable IP/CIDR blocklists (Spamhaus DROP, CrowdSec raw IP lists,
    # FireHOL, ...). Each list is downloaded about once a day (never sooner
    # than MIN_INTERVAL after the last good download), merged into sorted,
    # non-overlapping ranges and stored in Redis. Sign-ups are checked locally
    # with a binary search; parsed lists are cached in memory per process.
    class Blocklists
      TIMEOUT = 20
      MAX_BYTES = 20 * 1024 * 1024
      MAX_ENTRIES = 500_000
      # Keep a list for 7 days, so a few failed downloads don't empty it.
      TTL = 7.days.to_i
      # CrowdSec's free plan allows one download per integration every 24 hours.
      # Waiting a little longer keeps every list inside that limit.
      MIN_INTERVAL = 24.hours + 10.minutes
      # When a provider answers 429 without saying how long to wait.
      DEFAULT_BACKOFF = 6.hours

      class TooLargeError < StandardError
      end

      class DisallowedUrlError < StandardError
      end

      class DownloadError < StandardError
      end

      class RateLimitedError < StandardError
        attr_reader :retry_at

        def initialize(retry_at)
          @retry_at = retry_at
          super("rate limited")
        end
      end

      @cache = {}
      @cache_mutex = Mutex.new

      class << self
        def enabled?
          SiteSetting.vetter_blocklists_enabled && urls.any?
        end

        # All configured lists, block tier first: { url => :silence | :review }.
        def lists
          result = {}
          split(SiteSetting.vetter_silence_blocklist_urls).each { |url| result[url] = :silence }
          split(SiteSetting.vetter_review_blocklist_urls).each { |url| result[url] ||= :review }
          result
        end

        def urls
          lists.keys
        end

        def split(value)
          value.to_s.split("|").map(&:strip).reject(&:blank?)
        end

        # Download every configured list. Returns { url => range count or nil on failure }.
        def refresh!
          urls.to_h { |url| [url, refresh_url!(url)] }
        end

        # Download only the lists that are due: never downloaded, last good
        # download at least MIN_INTERVAL ago, and not waiting out a rate limit.
        # `only` limits it to some of the configured URLs. Each list is checked
        # and downloaded under a lock, so two jobs never pull the same list at
        # once. Returns { url => range count or nil } for the lists it tried.
        def refresh_due!(now: Time.zone.now, only: nil)
          targets = only ? urls & Array(only) : urls
          targets.each_with_object({}) do |url, result|
            DistributedMutex.synchronize("vetter-blocklist-#{url_id(url)}", validity: 5.minutes) do
              result[url] = refresh_url!(url) if due?(url, now)
            end
          end
        end

        def due?(url, now = Time.zone.now)
          st = status(url)
          return true if st.blank?
          retry_at = parse_time(st["retry_at"])
          return false if retry_at && retry_at > now
          downloaded_at = parse_time(st["downloaded_at"])
          downloaded_at.nil? || downloaded_at + MIN_INTERVAL <= now
        end

        def parse_time(value)
          value.present? ? Time.zone.parse(value.to_s) : nil
        rescue ArgumentError
          nil
        end

        def refresh_url!(url)
          validate_url!(url)
          body = download(url)

          parsed = parse(body)
          ranges = merge(parsed)
          count = ranges[4].size + ranges[6].size
          version = SecureRandom.hex(8)
          Discourse.redis.multi do |tx|
            tx.setex(key(url), TTL, ranges.to_json)
            tx.setex(version_key(url), TTL, version)
          end
          record_status(url, entries: count, addresses: parsed.size)
          count
        rescue RateLimitedError => e
          Rails.logger.warn(
            "[discourse-vetter] blocklist #{safe(url)} rate limited until #{e.retry_at.utc.iso8601}",
          )
          record_status(
            url,
            error:
              "rate limited by the list provider, next try after #{e.retry_at.utc.strftime("%Y-%m-%d %H:%M")} UTC",
            retry_at: e.retry_at,
          )
          nil
        rescue TooLargeError
          Rails.logger.warn(
            "[discourse-vetter] blocklist #{safe(url)} is larger than 20 MB, skipped",
          )
          record_status(url, error: "larger than 20 MB")
          nil
        rescue DisallowedUrlError, FinalDestination::SSRFError => e
          Rails.logger.warn("[discourse-vetter] blocklist #{safe(url)} not allowed: #{e.message}")
          record_status(url, error: "URL not allowed")
          nil
        rescue DownloadError => e
          Rails.logger.warn("[discourse-vetter] blocklist #{safe(url)} #{e.message}")
          record_status(url, error: e.message)
          nil
        rescue StandardError => e
          Rails.logger.warn(
            "[discourse-vetter] blocklist #{safe(url)} failed: #{e.class}: #{e.message}",
          )
          record_status(url, error: e.class.name)
          nil
        end

        # Last download result per list, for the Status tab:
        # { "entries", "downloaded_at", "attempted_at", "error" }. A failed
        # download keeps the previous entries and downloaded_at.
        def status(url)
          raw = Discourse.redis.get(status_key(url))
          raw.present? ? JSON.parse(raw) : nil
        rescue StandardError
          nil
        end

        def record_status(url, entries: nil, addresses: nil, error: nil, retry_at: nil)
          now = Time.zone.now.iso8601
          data = status(url) || {}
          data["attempted_at"] = now
          data["error"] = error
          data["retry_at"] = retry_at&.iso8601
          if error.nil?
            data["entries"] = entries
            data["addresses"] = addresses
            data["downloaded_at"] = now
          end
          Discourse.redis.setex(status_key(url), 30.days.to_i, data.to_json)
        rescue StandardError
          nil
        end

        def status_key(url)
          "#{key(url)}:status"
        end

        # Only public http(s) hosts: blocks internal addresses, cloud metadata, etc.
        def validate_url!(url)
          uri = URI.parse(url)
          if %w[http https].exclude?(uri.scheme&.downcase) || uri.host.blank?
            raise DisallowedUrlError, "only http and https URLs are allowed"
          end
          FinalDestination::SSRFDetector.lookup_and_filter_ips(uri.host)
        rescue URI::InvalidURIError
          raise DisallowedUrlError, "invalid URL"
        end

        # Streams the response and stops at MAX_BYTES instead of buffering it all first.
        def download(url)
          body = +""
          response =
            Http.request(
              :get,
              url,
              headers: {
                "User-Agent" => "discourse-vetter",
              },
              timeout: TIMEOUT,
              max_bytes: MAX_BYTES,
            ) do |chunk|
              raise TooLargeError if body.bytesize + chunk.bytesize > MAX_BYTES
              body << chunk
            end

          raise RateLimitedError.new(retry_at_for(response)) if response.status == 429
          raise DownloadError, "returned HTTP #{response.status}" unless response.status == 200
          body
        end

        # When to try again after a 429: the provider's Retry-After (seconds or
        # an HTTP date) if given, otherwise DEFAULT_BACKOFF, kept between 1
        # minute and 2 days from now. due? separately waits MIN_INTERVAL after
        # the last good download, so the later of the two applies.
        def retry_at_for(response, now: Time.zone.now)
          header = response.headers && response.headers["Retry-After"]
          at =
            if header.to_s.strip.match?(/\A\d+\z/)
              now + header.to_i.seconds
            elsif header.present?
              begin
                Time.httpdate(header.to_s.strip).in_time_zone
              rescue ArgumentError
                nil
              end
            end
          at ||= now + DEFAULT_BACKOFF
          at = [at, now + 2.days].min
          at = [at, now + 1.minute].max
          at
        end

        # Accepts plain text (one IP/CIDR per line, ; # or // comments) and
        # Spamhaus-style NDJSON ({"cidr": "..."} per line).
        # Returns [[family, first_int, last_int], ...].
        def parse(body)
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
            addr = addr.native if addr.ipv6? && addr.ipv4_mapped?
            range = addr.to_range
            ranges << [addr.ipv4? ? 4 : 6, range.first.to_i, range.last.to_i]
          end
          ranges
        end

        # Sorts and merges overlapping or adjacent ranges, per address family.
        # Returns { 4 => [[first, last], ...], 6 => [...] }.
        def merge(ranges)
          result = { 4 => [], 6 => [] }
          ranges
            .group_by(&:first)
            .each do |family, list|
              merged = result[family]
              list
                .map { |_, first, last| [first, last] }
                .sort_by!(&:first)
                .each do |first, last|
                  if merged.any? && first <= merged.last[1] + 1
                    merged.last[1] = last if last > merged.last[1]
                  else
                    merged << [first, last]
                  end
                end
            end
          result
        end

        # The parsed list for a URL, cached in memory until the list is refreshed.
        def ranges_for(url)
          version = Discourse.redis.get(version_key(url))
          return nil if version.blank?

          cached = @cache_mutex.synchronize { @cache[url] }
          return cached[:ranges] if cached && cached[:version] == version

          raw = Discourse.redis.get(key(url))
          return nil if raw.blank?

          parsed = JSON.parse(raw)
          ranges = { 4 => parsed["4"] || [], 6 => parsed["6"] || [] }
          @cache_mutex.synchronize { @cache[url] = { version: version, ranges: ranges } }
          ranges
        end

        def clear_cache!
          @cache_mutex.synchronize { @cache.clear }
        end

        # A short fingerprint of a list URL, used to name lists in job arguments
        # so credentials in the URL are never stored with the job.
        def url_id(url)
          Digest::SHA1.hexdigest(url)[0, 16]
        end

        def key(url)
          "discourse-vetter:blocklist:#{Digest::SHA1.hexdigest(url)}"
        end

        def version_key(url)
          "#{key(url)}:version"
        end

        # True if the IP is on the downloaded copy of this list.
        def contains?(url, ip)
          addr = IPAddr.new(ip.to_s)
          addr = addr.native if addr.ipv6? && addr.ipv4_mapped?
          ranges = ranges_for(url)&.dig(addr.ipv4? ? 4 : 6)
          return false if ranges.blank?

          value = addr.to_i
          # Last range starting at or below the IP, then check its end.
          idx = ranges.bsearch_index { |first, _| first > value }
          candidate = idx.nil? ? ranges.last : (idx.zero? ? nil : ranges[idx - 1])
          !!(candidate && value <= candidate[1])
        end

        # Compact names for the Sign-ups tab: "Spamhaus" / "DROP", "CrowdSec" / "list".
        def label_for(url)
          host =
            begin
              URI.parse(url).host.to_s
            rescue StandardError
              ""
            end
          return "Spamhaus" if host.include?("spamhaus")
          return "CrowdSec" if host.include?("crowdsec")
          return "FireHOL" if url.include?("firehol")
          return "Vetter" if VetterList.vetter_url?(url)
          host.sub(/\Awww\./, "").presence || "IP list"
        end

        def short_for(url)
          return "DROP" if url.include?("spamhaus") && url.include?("drop")
          "listed"
        end

        # Hides credentials (user:password@) and query strings (?token=...) in logs.
        def safe(url)
          url.to_s.sub(%r{\A([a-z][a-z0-9+.-]*://)[^/@]*@}i, '\1').split(/[?#]/, 2).first
        end
      end

      # How the last check went: "ok", "no_data" (no list downloaded yet) or "failed".
      attr_reader :status

      # Returns a Match if the IP is on any downloaded list, nil otherwise.
      # Vetter lists are checked separately by VetterList, which adds details.
      def vet(ip)
        IPAddr.new(ip) # raises on an invalid IP, before anything else
        @status = "failed"
        lists = self.class.lists.reject { |url, _| VetterList.vetter_url?(url) }
        loaded = lists.keys.any? { |url| self.class.ranges_for(url) }

        lists.each do |url, tier|
          next unless self.class.contains?(url, ip)

          @status = "ok"
          return(
            Match.new(
              source: "Blocklist",
              tier: tier,
              label: self.class.label_for(url),
              short: self.class.short_for(url),
              ip_related: true,
              reason: "IP is on #{self.class.label_for(url)} (a #{tier} list)",
              detail: "listed on #{self.class.safe(url)}",
            )
          )
        end
        @status = loaded ? "ok" : "no_data"
        nil
      rescue StandardError => e
        Rails.logger.warn("[discourse-vetter] blocklist check failed: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end
