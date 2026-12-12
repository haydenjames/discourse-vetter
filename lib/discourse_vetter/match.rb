# frozen_string_literal: true

module ::DiscourseVetter
  # One source flagging a sign-up, e.g.
  # source: "AbuseIPDB", tier: :silence, detail: "score 87%, 14 reports".
  # Tiers: :review (review queue only) and :silence (silence + review queue).
  Match =
    Struct.new(:source, :detail, :tier, keyword_init: true) do
      def silence?
        tier == :silence
      end

      def to_s
        "#{source} (#{tier}): #{detail}"
      end
    end

  # The tier for a score, given the review and silence thresholds. nil = no match.
  def self.tier_for(score, review:, silence:)
    return :silence if score >= silence
    return :review if score >= review
    nil
  end
end
