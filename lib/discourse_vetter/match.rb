# frozen_string_literal: true

module ::DiscourseVetter
  # One source flagging a sign-up, e.g.
  # source: "AbuseIPDB", tier: :silence, detail: "score 87%, 14 reports".
  # Tiers: :review (review queue only) and :silence (silence + review queue).
  #
  # label/short are the compact form for the Sign-ups tab ("SFS IP", "17× · 79%").
  # link is "abuseipdb" or "sfs_ip" when there is a public page for the IP.
  # ip_related is false for matches about the email address, which are never
  # mentioned in AbuseIPDB reports.
  # reason names the rule that fired, e.g. "AbuseIPDB score 21% reached the
  # review threshold (20%)". Shown in the review note and on the Sign-ups tab.
  # data holds structured details for the Sign-ups tab (Vetter: hits,
  # categories, first and last seen).
  Match =
    Struct.new(
      :source,
      :detail,
      :tier,
      :label,
      :short,
      :link,
      :ip_related,
      :reason,
      :data,
      keyword_init: true,
    ) do
      def silence?
        tier == :silence
      end

      def to_s
        "#{source} (#{tier}): #{detail}"
      end

      def as_finding
        {
          source: source,
          tier: tier.to_s,
          label: label || source,
          short: short.presence || detail.to_s.truncate(40),
          detail: detail,
          link: link,
          ip_related: ip_related != false,
          reason: reason,
          data: data.presence,
        }.compact
      end
    end

  # The tier for a score, given the review and silence thresholds. nil = no match.
  def self.tier_for(score, review:, silence:)
    return :silence if score >= silence
    return :review if score >= review
    nil
  end
end
