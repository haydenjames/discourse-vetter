# frozen_string_literal: true

module ::DiscourseVetter
  # Runs every enabled source for an IP and/or email address. Used by the
  # sign-up job and by the "Test an IP or email" box on the Status tab.
  class Vetter
    Result =
      Struct.new(:matches, :abuseipdb, :sources, keyword_init: true) do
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
      # How each enabled source's check went: ok, cached, no_data or failed.
      sources = {}

      if ip && Sources::Abuseipdb.enabled?
        source = Sources::Abuseipdb.new
        abuseipdb = source.check(ip)
        sources["abuseipdb"] = source.status
        match = source.match_for(abuseipdb)
        matches << match if match
        # Also say it's a hosting IP when the score only reached review tier.
        unless match&.silence?
          datacenter = source.datacenter_match_for(abuseipdb)
          matches << datacenter if datacenter
        end
      end

      if ip && Sources::VetterList.enabled?
        vetter = Sources::VetterList.new
        match = vetter.vet(ip)
        sources["vetter"] = vetter.status
        matches << match if match
      end

      if Sources::StopForumSpam.enabled? && (ip || email.present?)
        sfs = Sources::StopForumSpam.new
        matches.concat(sfs.vet(ip: ip, email: email))
        sources["stopforumspam"] = sfs.status if sfs.status
      end

      if ip && Sources::Blocklists.enabled? &&
           Sources::Blocklists.urls.any? { |url| !Sources::VetterList.vetter_url?(url) }
        lists = Sources::Blocklists.new
        match = lists.vet(ip)
        sources["blocklists"] = lists.status
        matches << match if match
      end

      if ip && Sources::History.enabled?
        history = Sources::History.new
        match = history.vet(ip)
        sources["history"] = history.status
        matches << match if match
      end

      Result.new(matches: matches, abuseipdb: abuseipdb, sources: sources.compact)
    end
  end
end
