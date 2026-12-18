# frozen_string_literal: true

module ::Jobs
  # Runs hourly, but each list is only downloaded when it is due (about once a
  # day, and not while a provider's rate limit is in effect). The name is kept
  # from earlier versions, when this ran once a day.
  class VetterRefreshBlocklistsDaily < ::Jobs::Scheduled
    every 1.hour

    def execute(_args)
      return unless SiteSetting.vetter_enabled && SiteSetting.vetter_blocklists_enabled

      ::DiscourseVetter::Sources::Blocklists.refresh_due!
    end
  end
end
