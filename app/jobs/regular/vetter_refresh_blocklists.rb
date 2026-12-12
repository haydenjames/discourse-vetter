# frozen_string_literal: true

module ::Jobs
  class VetterRefreshBlocklists < ::Jobs::Base
    sidekiq_options retry: false

    def execute(_args)
      return unless SiteSetting.vetter_enabled && SiteSetting.vetter_blocklists_enabled

      ::DiscourseVetter::Sources::Blocklists.refresh!
    end
  end
end
