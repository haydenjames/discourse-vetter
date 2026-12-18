# frozen_string_literal: true

module ::Jobs
  class VetterRefreshBlocklists < ::Jobs::Base
    sidekiq_options retry: false

    # With list_ids: downloads those lists now (lists just added in the
    # settings, named by fingerprint so credentials never sit in job data).
    # Without: downloads the lists that are due.
    def execute(args)
      return unless SiteSetting.vetter_enabled && SiteSetting.vetter_blocklists_enabled

      blocklists = ::DiscourseVetter::Sources::Blocklists
      ids = Array(args && (args[:list_ids] || args["list_ids"]))
      if ids.any?
        # Lists removed again before the job ran are simply skipped.
        urls = blocklists.urls.select { |url| ids.include?(blocklists.url_id(url)) }
        blocklists.refresh_due!(only: urls) if urls.any?
      else
        blocklists.refresh_due!
      end
    end
  end
end
