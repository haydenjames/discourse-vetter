# frozen_string_literal: true

module ::Jobs
  class VetterRefreshBlocklistsDaily < ::Jobs::Scheduled
    every 1.day

    def execute(_args)
      return unless SiteSetting.vetter_enabled && SiteSetting.vetter_blocklists_enabled

      ::DiscourseVetter::Sources::Blocklists.refresh!
    end
  end
end
