# frozen_string_literal: true

module ::DiscourseVetter
  # Runs every enabled source for an IP and/or email address. Used by the
  # sign-up job and by the "Test an IP or email" box on the Status tab.
  class Vetter
    Result =
      Struct.new(:matches, :abuseipdb, keyword_init: true) do
        # :silence if any match is silence tier, :review if any match, else nil.
        def tier
          return nil if matches.empty?
          matches.any?(&:silence?) ? :silence : :review
        end

        def abuseipdb_score
          abuseipdb&.score
        end
      end

    # ip must already be normalized and checkable (or nil).
    def self.run(ip:, email:)
      matches = []
      abuseipdb = nil

      if ip && Sources::Abuseipdb.enabled?
        source = Sources::Abuseipdb.new
        abuseipdb = source.check(ip)
        match = source.match_for(abuseipdb)
        matches << match if match
        # Also say it's a hosting IP when the score only reached review tier.
        unless match&.silence?
          datacenter = source.datacenter_match_for(abuseipdb)
          matches << datacenter if datacenter
        end
      end

      if Sources::StopForumSpam.enabled? && (ip || email.present?)
        matches.concat(Sources::StopForumSpam.new.vet(ip: ip, email: email))
      end

      if ip && Sources::Blocklists.enabled?
        match = Sources::Blocklists.new.vet(ip)
        matches << match if match
      end

      if ip && Sources::History.enabled?
        match = Sources::History.new.vet(ip)
        matches << match if match
      end

      Result.new(matches: matches, abuseipdb: abuseipdb)
    end
  end
end
