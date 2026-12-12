# frozen_string_literal: true

module ::DiscourseVetter
  # One source flagging a sign-up, e.g. source: "AbuseIPDB", detail: "score 87, 14 reports".
  Match =
    Struct.new(:source, :detail, keyword_init: true) do
      def to_s
        "#{source}: #{detail}"
      end
    end
end
