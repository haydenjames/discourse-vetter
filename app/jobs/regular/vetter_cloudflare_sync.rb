# frozen_string_literal: true

module ::Jobs
  # Brings the Cloudflare IP list up to date (see DiscourseVetter::CloudflareSync).
  class VetterCloudflareSync < ::Jobs::Base
    sidekiq_options retry: false

    def execute(args)
      if args[:clear]
        ::DiscourseVetter::CloudflareSync.new.clear!
      else
        ::DiscourseVetter::CloudflareSync.new.run(manual: !!args[:manual])
      end
    end
  end
end
