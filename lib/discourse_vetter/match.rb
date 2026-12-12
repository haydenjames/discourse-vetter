# frozen_string_literal: true

module ::DiscourseVetter
  # One source flagging a sign-up, e.g.
  # source: "AbuseIPDB", tier: :block, detail: "score 87%, 14 reports".
  # Tiers: :screen (review queue only) and :block (silence + review queue).
  Match =
    Struct.new(:source, :detail, :tier, keyword_init: true) do
      def block?
        tier == :block
      end

      def to_s
        "#{source} (#{tier}): #{detail}"
      end
    end

  # The tier for a score, given the screen and block thresholds. nil = no match.
  def self.tier_for(score, screen:, block:)
    return :block if score >= block
    return :screen if score >= screen
    nil
  end
end
