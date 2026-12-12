# frozen_string_literal: true

module ::DiscourseAbuseipdb
  # Minimal AbuseIPDB APIv2 client. Every method fails open: on any error it
  # returns nil (check) or false (report) and never raises, so a slow or
  # unavailable AbuseIPDB can never break sign-ups or moderation.
  class Client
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

    def initialize(api_key = SiteSetting.abuseipdb_api_key)
      @api_key = api_key
    end

    def check(ip, max_age_days: SiteSetting.abuseipdb_max_age_days)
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
      Rails.logger.warn("[discourse-abuseipdb] check failed for #{ip}: #{e.class}: #{e.message}")
      nil
    end

    def report(ip, categories:, comment:)
      response =
        Excon.post(
          "#{BASE_URL}/report",
          body:
            URI.encode_www_form(ip: ip, categories: Array(categories).join(","), comment: comment),
          headers: headers.merge("Content-Type" => "application/x-www-form-urlencoded"),
          connect_timeout: TIMEOUT,
          read_timeout: TIMEOUT,
          write_timeout: TIMEOUT,
        )

      return true if response.status == 200

      log_failure("report", response)
      false
    rescue StandardError => e
      Rails.logger.warn("[discourse-abuseipdb] report failed for #{ip}: #{e.class}: #{e.message}")
      false
    end

    private

    def headers
      { "Key" => @api_key, "Accept" => "application/json" }
    end

    def log_failure(action, response)
      detail =
        begin
          JSON.parse(response.body)["errors"]&.map { |e| e["detail"] }&.join("; ")
        rescue StandardError
          nil
        end
      Rails.logger.warn(
        "[discourse-abuseipdb] #{action} returned HTTP #{response.status}#{detail ? ": #{detail}" : ""}",
      )
    end

    def cache_key(ip)
      "discourse-abuseipdb:check:#{ip}"
    end

    def read_cache(ip)
      return nil if SiteSetting.abuseipdb_cache_hours.zero?
      raw = Discourse.redis.get(cache_key(ip))
      return nil if raw.blank?
      Result.new(**JSON.parse(raw).symbolize_keys)
    rescue StandardError
      nil
    end

    def write_cache(ip, result)
      return if SiteSetting.abuseipdb_cache_hours.zero?
      Discourse.redis.setex(
        cache_key(ip),
        SiteSetting.abuseipdb_cache_hours.hours.to_i,
        result.to_h.to_json,
      )
    end
  end
end
