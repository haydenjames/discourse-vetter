# frozen_string_literal: true

module ::DiscourseVetter
  # Runs every enabled source for an IP and/or email address. Used by the
  # sign-up job and by the "Test an IP or email" box on the Status tab.
  class Vetter
    Result =
      Struct.new(:matches, :abuseipdb_score, keyword_init: true) do
        # :silence if any match is silence tier, :review if any match, else nil.
        def tier
          return nil if matches.empty?
          matches.any?(&:silence?) ? :silence : :review
        end
      end

    # ip must already be normalized and checkable (or nil).
    def self.run(ip:, email:)
      matches = []
      score = nil

      if ip && Sources::Abuseipdb.enabled?
        source = Sources::Abuseipdb.new
        result = source.check(ip)
        score = result&.score
        match = source.match_for(result)
        matches << match if match
      end

      if Sources::StopForumSpam.enabled? && (ip || email.present?)
        matches.concat(Sources::StopForumSpam.new.vet(ip: ip, email: email))
      end

      if ip && Sources::Blocklists.enabled?
        match = Sources::Blocklists.new.vet(ip)
        matches << match if match
      end

      Result.new(matches: matches, abuseipdb_score: score)
    end
  end
end
