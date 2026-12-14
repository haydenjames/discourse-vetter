# frozen_string_literal: true

require "digest/md5"

module ::DiscourseVetter
  module Sources
    # StopForumSpam lookup (https://www.stopforumspam.com/usage). No API key is
    # needed. The email address is only ever sent as an MD5 hash. Fails open.
    class StopForumSpam
      API_URL = "https://api.stopforumspam.org/api"
      TIMEOUT = 5

      def self.enabled?
        SiteSetting.vetter_stopforumspam_enabled &&
          (
            SiteSetting.vetter_stopforumspam_check_email ||
              SiteSetting.vetter_stopforumspam_check_ip
          )
      end

      # Returns an array of Matches (possibly empty).
      def vet(ip:, email:)
        query = { json: 1 }
        query[:ip] = ip if SiteSetting.vetter_stopforumspam_check_ip && ip.present?
        if SiteSetting.vetter_stopforumspam_check_email && email.present?
          query[:emailhash] = Digest::MD5.hexdigest(email.to_s.strip.downcase)
        end
        return [] if query.keys == [:json]

        response =
          Excon.get(
            API_URL,
            query: query,
            headers: {
              "Accept" => "application/json",
            },
            connect_timeout: TIMEOUT,
            read_timeout: TIMEOUT,
            write_timeout: TIMEOUT,
          )

        unless response.status == 200
          Rails.logger.warn("[discourse-vetter] StopForumSpam returned HTTP #{response.status}")
          return []
        end

        data = JSON.parse(response.body)
        return [] unless data["success"].to_i == 1

        matches = []
        { "emailhash" => "email", "ip" => "IP" }.each do |key, label|
          entry = data[key]
          next unless entry.is_a?(Hash) && entry["appears"].to_i == 1
          confidence = entry["confidence"].to_f
          tier =
            ::DiscourseVetter.tier_for(
              confidence,
              review: SiteSetting.vetter_stopforumspam_review_confidence,
              silence: SiteSetting.vetter_stopforumspam_silence_confidence,
            )
          next if tier.nil?

          matches << Match.new(
            source: "StopForumSpam",
            tier: tier,
            label: "SFS #{label}",
            short: "#{entry["frequency"].to_i}× · #{confidence.round}%",
            link: key == "ip" ? "sfs_ip" : nil,
            ip_related: key == "ip",
            detail:
              "#{label} listed #{entry["frequency"].to_i} times, confidence #{confidence.round}%" \
                "#{entry["lastseen"].present? ? ", last seen #{entry["lastseen"]}" : ""}",
          )
        end
        matches
      rescue StandardError => e
        Rails.logger.warn("[discourse-vetter] StopForumSpam check failed: #{e.class}: #{e.message}")
        []
      end
    end
  end
end
