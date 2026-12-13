# frozen_string_literal: true

# 0.6.0: show each sign-up's network type, provider and country on the Sign-ups tab.
class AddNetworkToDiscourseVetterChecks < ActiveRecord::Migration[8.0]
  def change
    add_column :discourse_vetter_checks, :usage_type, :string
    add_column :discourse_vetter_checks, :isp, :string
    add_column :discourse_vetter_checks, :country_code, :string
  end
end
