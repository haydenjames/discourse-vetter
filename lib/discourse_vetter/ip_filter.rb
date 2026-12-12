# frozen_string_literal: true

require "ipaddr"

module ::DiscourseVetter
  # Decides whether an IP is worth checking or reporting at all.
  module IpFilter
    def self.checkable?(ip)
      addr = parse(ip)
      return false if addr.nil?
      return false if addr.private? || addr.loopback? || addr.link_local?
      return false if allowlisted?(addr)
      true
    end

    # The address as it should be sent to lookup services (IPv4-mapped IPv6 → IPv4).
    def self.normalize(ip)
      parse(ip)&.to_s || ip.to_s
    end

    def self.allowlisted?(addr)
      SiteSetting
        .vetter_ip_allowlist
        .split("|")
        .map(&:strip)
        .reject(&:blank?)
        .any? do |entry|
          IPAddr.new(entry).include?(addr)
        rescue IPAddr::Error
          false
        end
    end

    def self.parse(ip)
      return nil if ip.blank?
      addr = IPAddr.new(ip.to_s)
      # ::ffff:1.2.3.4 (IPv4-mapped IPv6, common behind some proxies) is treated as 1.2.3.4.
      addr = addr.native if addr.ipv6? && addr.ipv4_mapped?
      # Only single addresses are checked or reported, never ranges.
      single = addr.ipv4? ? addr.prefix == 32 : addr.prefix == 128
      single ? addr : nil
    rescue IPAddr::Error
      nil
    end
  end
end
