# frozen_string_literal: true

module ::DiscourseVetter
  module Sources
    # AbuseIPDB APIv2. Every method fails open: on any error it returns nil
    # (check) or false (report) and never raises.
    class Abuseipdb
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
          keyword_init: true,
        )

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

        tier =
          ::DiscourseVetter.tier_for(
            result.score,
            review: SiteSetting.vetter_abuseipdb_review_score,
            silence: SiteSetting.vetter_abuseipdb_silence_score,
          )
        return nil if tier.nil?

        Match.new(
          source: "AbuseIPDB",
          tier: tier,
          detail:
            "score #{result.score}%, #{result.total_reports} reports" \
              "#{result.usage_type.present? ? ", #{result.usage_type}" : ""}" \
              "#{result.isp.present? ? ", #{result.isp}" : ""}" \
              "#{result.country_code.present? ? " (#{result.country_code})" : ""}",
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
          detail:
            "data center or hosting IP#{where.present? ? " (#{where})" : ""}, score #{result.score}%",
        )
      end

      def check(ip, max_age_days: SiteSetting.vetter_abuseipdb_max_age_days)
        cached = read_cache(ip)
        return cached if cached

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
          )
        write_cache(ip, result)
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
