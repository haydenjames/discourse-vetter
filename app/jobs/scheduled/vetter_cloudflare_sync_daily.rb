# frozen_string_literal: true

module ::Jobs
  # Safety net: catches changes Discourse makes without callbacks, such as
  # the daily /24 roll-up, and anything a failed sync missed.
  class VetterCloudflareSyncDaily < ::Jobs::Scheduled
    every 1.day

    def execute(_args)
      return unless ::DiscourseVetter::CloudflareSync.enabled?

      Discourse.redis.set(::DiscourseVetter::CloudflareSync::DIRTY_KEY, "1", ex: 1.day.to_i)
      ::DiscourseVetter::CloudflareSync.new.run
    end
  end
end
