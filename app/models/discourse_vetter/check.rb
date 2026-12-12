# frozen_string_literal: true

module ::DiscourseVetter
  # One vetted sign-up: what the sources said and what the plugin did.
  class Check < ActiveRecord::Base
    self.table_name = "discourse_vetter_checks"

    # Rows older than this are deleted daily.
    RETENTION = 180.days

    scope :flagged, -> { where.not(tier: nil) }
  end
end
