# frozen_string_literal: true

# 0.13.0: how each source's check went (ok, cached, no_data, failed), so a
# "clean" result that a source could not fully check is visible.
class AddSourcesToDiscourseVetterChecks < ActiveRecord::Migration[8.0]
  def change
    add_column :discourse_vetter_checks, :sources, :jsonb
  end
end
