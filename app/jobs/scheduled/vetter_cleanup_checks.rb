# frozen_string_literal: true

module ::Jobs
  # Deletes Sign-ups tab rows older than 180 days.
  class VetterCleanupChecks < ::Jobs::Scheduled
    every 1.day

    def execute(_args)
      ::DiscourseVetter::Check.where("created_at < ?", ::DiscourseVetter::Check::RETENTION.ago).delete_all
    end
  end
end
