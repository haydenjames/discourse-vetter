# frozen_string_literal: true

module ::DiscourseVetter
  module Sources
    # AbuseIPDB APIv2. Every method fails open: on any error it returns nil
    # (check) or false (report) and never raises.
    class Abuseipdb
      # How the last check went: "ok", "cached" or "failed".
      attr_reader :status

      BASE_URL = "https://api.abuseipdb.com/api/v2"
      TIMEOUT = 5

      Result =
        Struct.new(
          :ip,
          :score,
          :total_reports,
          :usage_type,
          :isp,
          :country_code,
          :is_whitelisted,
          :last_reported_at,
          :distinct_users,
          :categories,
          keyword_init: true,
        )

      # https://www.abuseipdb.com/categories
      CATEGORIES = {
        1 => "DNS Compromise",
        2 => "DNS Poisoning",
        3 => "Fraud Orders",
        4 => "DDoS Attack",
        5 => "FTP Brute-Force",
        6 => "Ping of Death",
        7 => "Phishing",
        8 => "Fraud VoIP",
        9 => "Open Proxy",
        10 => "Web Spam",
        11 => "Email Spam",
        12 => "Blog Spam",
        13 => "VPN IP",
        14 => "Port Scan",
        15 => "Hacking",
        16 => "SQL Injection",
        17 => "Spoofing",
        18 => "Brute-Force",
        19 => "Bad Web Bot",
        20 => "Exploited Host",
        21 => "Web App Attack",
        22 => "SSH",
        23 => "IoT Targeted",
      }.freeze

      QUOTA_KEY = "discourse-vetter:abuseipdb:quota"

      def self.enabled?
        SiteSetting.vetter_abuseipdb_api_key.present?
      end

      # Daily check quota as last reported by AbuseIPDB's rate-limit headers:
      # { "limit" => 1000, "remaining" => 987, "at" => "2026-12-12T17:00:00Z" } or nil.
      def self.quota
        raw = Discourse.redis.get(QUOTA_KEY)
        raw.present? ? JSON.parse(raw) : nil
      rescue StandardError
        nil
      end

      def initialize(api_key = SiteSetting.vetter_abuseipdb_api_key)
        @api_key = api_key
      end

      # Returns a Match (review or silence tier) or nil.
      def vet(ip)
        match_for(check(ip))
      end

      def match_for(result)
        return nil if result.nil? || result.is_whitelisted

        review = SiteSetting.vetter_abuseipdb_review_score
        silence = SiteSetting.vetter_abuseipdb_silence_score
        tier = ::DiscourseVetter.tier_for(result.score, review: review, silence: silence)
        return nil if tier.nil?
        threshold = tier == :silence ? silence : review

        Match.new(
          source: "AbuseIPDB",
          tier: tier,
          label: "AbuseIPDB",
          short:
            if result.categories.present?
              result.categories.first(2).join(" · ")
            else
              "#{result.score}% · #{result.total_reports} reports"
            end,
          link: "abuseipdb",
          ip_related: true,
          reason: "AbuseIPDB score #{result.score}% reached the #{tier} threshold (#{threshold}%)",
          detail:
            "score #{result.score}%, #{result.total_reports} reports" \
              "#{result.usage_type.present? ? ", #{result.usage_type}" : ""}" \
              "#{result.isp.present? ? ", #{result.isp}" : ""}" \
              "#{result.country_code.present? ? " (#{result.country_code})" : ""}" \
              "#{result.categories.present? ? ". Reported for: #{result.categories.join(", ")}" : ""}",
        )
      end

      DATACENTER_USAGE = "Data Center/Web Hosting/Transit"

      # Review-tier match for hosting / data-center IPs, if that option is on.
      # Not added when the score alone already means silence.
      def datacenter_match_for(result)
        return nil unless SiteSetting.vetter_review_datacenter_ips
        return nil if result.nil? || result.is_whitelisted
        return nil unless result.usage_type == DATACENTER_USAGE

        where = [result.isp, result.country_code].compact_blank.join(", ")
        Match.new(
          source: "AbuseIPDB",
          tier: :review,
          label: "Hosting",
          short:
            result
              .isp
              .to_s
              .sub(/,?\s+(LLC|Inc\.?|Ltd\.?|Holdings|Limited|GmbH|B\.V\.)\b.*/i, "")
              .truncate(24)
              .presence || "data center",
          link: "abuseipdb",
          ip_related: true,
          reason: "data center or hosting IP, and data center sign-ups are set to be reviewed",
          detail:
            "data center or hosting IP#{where.present? ? " (#{where})" : ""}, score #{result.score}%",
        )
      end

      def check(ip, max_age_days: SiteSetting.vetter_abuseipdb_max_age_days)
        cached = read_cache(ip)
        if cached
          @status = "cached"
          return cached
        end
        @status = "failed"

        response =
          Excon.get(
            "#{BASE_URL}/check",
            query: {
              ipAddress: ip,
              maxAgeInDays: max_age_days,
            },
            headers: headers,
            connect_timeout: TIMEOUT,
            read_timeout: TIMEOUT,
            write_timeout: TIMEOUT,
          )

        record_quota(response)

        unless response.status == 200
          log_failure("check", response)
          return nil
        end

        data = JSON.parse(response.body)["data"] || {}
        result =
          Result.new(
            ip: data["ipAddress"] || ip,
            score: data["abuseConfidenceScore"].to_i,
            total_reports: data["totalReports"].to_i,
            usage_type: data["usageType"],
            isp: data["isp"],
            country_code: data["countryCode"],
            is_whitelisted: !!data["isWhitelisted"],
            last_reported_at: data["lastReportedAt"],
            distinct_users: data["numDistinctUsers"].to_i,
            categories: [],
          )
        result.categories = categories_for(ip, max_age_days) if result.total_reports.positive?
        write_cache(ip, result)
        @status = "ok"
        result
      rescue StandardError => e
        Rails.logger.warn(
          "[discourse-vetter] AbuseIPDB check failed for #{ip}: #{e.class}: #{e.message}",
        )
        nil
      end

      def report(ip, categories:, comment:)
        response =
          Excon.post(
            "#{BASE_URL}/report",
            body:
              URI.encode_www_form(
                ip: ip,
                categories: Array(categories).join(","),
                comment: comment,
              ),
            headers: headers.merge("Content-Type" => "application/x-www-form-urlencoded"),
            connect_timeout: TIMEOUT,
            read_timeout: TIMEOUT,
            write_timeout: TIMEOUT,
          )

        return true if response.status == 200

        log_failure("report", response)
        false
      rescue StandardError => e
        Rails.logger.warn(
          "[discourse-vetter] AbuseIPDB report failed for #{ip}: #{e.class}: #{e.message}",
        )
        false
      end

      private

      # The most common report categories for an IP, most frequent first.
      # Uses the separate /reports endpoint (its own daily limit); fails open.
      def categories_for(ip, max_age_days)
        response =
          Excon.get(
            "#{BASE_URL}/reports",
            query: {
              ipAddress: ip,
              maxAgeInDays: max_age_days,
              perPage: 50,
              page: 1,
            },
            headers: headers,
            connect_timeout: TIMEOUT,
            read_timeout: TIMEOUT,
            write_timeout: TIMEOUT,
          )
        return [] unless response.status == 200

        results = JSON.parse(response.body).dig("data", "results") || []
        results
          .flat_map { |r| Array(r["categories"]) }
          .tally
          .sort_by { |_, n| -n }
          .filter_map { |id, _| CATEGORIES[id.to_i] }
          .first(4)
      rescue StandardError
        []
      end

      def headers
        { "Key" => @api_key, "Accept" => "application/json" }
      end

      def record_quota(response)
        limit = response.headers["X-RateLimit-Limit"]
        remaining = response.headers["X-RateLimit-Remaining"]
        return if limit.blank? || remaining.blank?

        Discourse.redis.setex(
          QUOTA_KEY,
          2.days.to_i,
          { limit: limit.to_i, remaining: remaining.to_i, at: Time.zone.now.iso8601 }.to_json,
        )
      rescue StandardError
        nil
      end

      def log_failure(action, response)
        detail =
          begin
            JSON.parse(response.body)["errors"]&.map { |e| e["detail"] }&.join("; ")
          rescue StandardError
            nil
          end
        Rails.logger.warn(
          "[discourse-vetter] AbuseIPDB #{action} returned HTTP #{response.status}#{detail ? ": #{detail}" : ""}",
        )
      end

      def cache_key(ip)
        "discourse-vetter:abuseipdb:#{ip}"
      end

      def read_cache(ip)
        return nil if SiteSetting.vetter_abuseipdb_cache_hours.zero?
        raw = Discourse.redis.get(cache_key(ip))
        return nil if raw.blank?
        Result.new(**JSON.parse(raw).symbolize_keys)
      rescue StandardError
        nil
      end

      def write_cache(ip, result)
        return if SiteSetting.vetter_abuseipdb_cache_hours.zero?
        Discourse.redis.setex(
          cache_key(ip),
          SiteSetting.vetter_abuseipdb_cache_hours.hours.to_i,
          result.to_h.to_json,
        )
      end
    end
  end
end
