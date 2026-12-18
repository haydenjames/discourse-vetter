# frozen_string_literal: true

require "ipaddr"

module ::DiscourseVetter
  # Mirrors Discourse's blocked IPs (Screened IPs with action "block") into a
  # Cloudflare custom IP list, which the admin references from one WAF custom
  # rule (e.g. Managed Challenge). Only the list's items are ever changed.
  #
  # Each sync compares the list with the database and sends only the
  # difference, so it also catches changes Discourse makes without callbacks
  # (roll-ups, expiry). Items carry the comment "discourse-vetter:<hostname>";
  # a forum only removes its own items, and never touches a list holding
  # entries Vetter didn't add. Fails open: errors never affect Discourse.
  class CloudflareSync
    API = "https://api.cloudflare.com/client/v4"
    TIMEOUT = 10
    PAGE = 500
    BATCH = 500
    COMMENT_PREFIX = "discourse-vetter"
    MAX_TRIES = 3
    POLL_TRIES = 60
    BRAKE_MIN = 100

    LOCK_KEY = "discourse-vetter:cloudflare:lock"
    DIRTY_KEY = "discourse-vetter:cloudflare:dirty"
    SCHEDULED_KEY = "discourse-vetter:cloudflare:scheduled"
    STATUS_KEY = "discourse-vetter:cloudflare:status"
    DEBOUNCE = 60

    # Addresses that must never be sent: private, loopback, link-local,
    # carrier-grade NAT, multicast and reserved ranges.
    RESERVED =
      %w[
        0.0.0.0/8
        10.0.0.0/8
        100.64.0.0/10
        127.0.0.0/8
        169.254.0.0/16
        172.16.0.0/12
        192.168.0.0/16
        224.0.0.0/4
        240.0.0.0/4
        ::/128
        ::1/128
        fc00::/7
        fe80::/10
        ff00::/8
      ].map { |r| IPAddr.new(r) }.freeze

    class Error < StandardError
    end

    # Returned to the Status tab as a notice, not an error.
    class Paused < StandardError
    end

    def self.configured?
      SiteSetting.vetter_cloudflare_api_token.present? &&
        SiteSetting.vetter_cloudflare_account_id.present? &&
        SiteSetting.vetter_cloudflare_list_name.present?
    end

    def self.enabled?
      SiteSetting.vetter_enabled && SiteSetting.vetter_cloudflare_sync && configured?
    end

    # Called when a blocked IP is added, changed or removed. Marks the list as
    # out of date and schedules one sync about a minute later, so a burst of
    # blocks becomes a single sync.
    def self.request!
      return unless enabled?

      Discourse.redis.set(DIRTY_KEY, "1", ex: 1.day.to_i)
      if Discourse.redis.set(SCHEDULED_KEY, "1", nx: true, ex: DEBOUNCE * 3)
        Jobs.enqueue_in(DEBOUNCE.seconds, :vetter_cloudflare_sync)
      end
    rescue StandardError => e
      Rails.logger.warn("[discourse-vetter] could not schedule Cloudflare sync: #{e.class}")
    end

    def self.status
      JSON.parse(Discourse.redis.get(STATUS_KEY) || "{}")
    rescue JSON::ParserError
      {}
    end

    # "203.0.113.7", "203.0.113.0/24", "2001:db8::1": one canonical form for
    # both sides of the comparison and for what is sent.
    def self.canonical(ip)
      addr = ip.is_a?(IPAddr) ? ip : IPAddr.new(ip.to_s.strip)
      addr = addr.native if addr.ipv6? && addr.ipv4_mapped?
      full = addr.ipv4? ? 32 : 128
      addr.prefix == full ? addr.to_s : "#{addr}/#{addr.prefix}"
    rescue IPAddr::Error
      nil
    end

    def self.acceptable?(addr)
      return false if addr.ipv4? && addr.prefix < 8
      return false if addr.ipv6? && addr.prefix < 12
      RESERVED.none? { |r| r.family == addr.family && (r.include?(addr) || addr.include?(r)) }
    end

    def comment
      "#{COMMENT_PREFIX}:#{Discourse.current_hostname}"
    end

    # Runs syncs until the list is up to date. Only one runs at a time per
    # site (Redis lock with an expiry); a trigger that arrives meanwhile sets
    # the dirty flag, which makes the running sync go round once more.
    def run(manual: false)
      Discourse.redis.del(SCHEDULED_KEY)
      return :disabled unless self.class.enabled?
      Discourse.redis.set(DIRTY_KEY, "1", ex: 1.day.to_i) if manual

      token = SecureRandom.hex(16)
      unless Discourse.redis.set(LOCK_KEY, token, nx: true, ex: 15.minutes.to_i)
        # Another sync is running and will normally see the dirty flag. Check
        # again later in case it had already finished its last pass.
        Jobs.enqueue_in(DEBOUNCE.seconds, :vetter_cloudflare_sync) if Discourse.redis.get(DIRTY_KEY)
        return :busy
      end

      begin
        result = nil
        while Discourse.redis.get(DIRTY_KEY)
          Discourse.redis.del(DIRTY_KEY)
          result = sync_once(manual: manual)
          manual = false
        end
        result
      ensure
        release_lock(token)
      end
    end

    # Removes this forum's own items. Used when sync is turned off.
    def clear!
      return :not_configured unless self.class.configured?

      token = SecureRandom.hex(16)
      return :busy unless Discourse.redis.set(LOCK_KEY, token, nx: true, ex: 15.minutes.to_i)

      begin
        list_id = find_list_id
        remote = list_items(list_id)
        guard_foreign!(remote)
        own = remote.select { |item| item["comment"] == comment }
        delete_items(list_id, own.map { |item| item["id"] })
        record(ok: true, action: "clear", cleared: own.size, items: 0)
        :cleared
      rescue StandardError => e
        record_error(e, action: "clear")
        :error
      ensure
        release_lock(token)
      end
    end

    # The IPs that should be in the list, newest activity first, capped.
    def desired
      cutoff = SiteSetting.vetter_cloudflare_max_age_days.days.ago
      activity = "GREATEST(created_at, COALESCE(last_match_at, created_at))"
      staff =
        User
          .where("admin OR moderator")
          .where.not(ip_address: nil)
          .pluck(:ip_address)
          .filter_map do |ip|
            if ip.is_a?(IPAddr)
              ip
            else
              (
                begin
                  IPAddr.new(ip.to_s)
                rescue StandardError
                  nil
                end
              )
            end
          end

      keys = []
      ScreenedIpAddress
        .where(action_type: ScreenedIpAddress.actions[:block])
        .where("#{activity} >= ?", cutoff)
        .order(Arel.sql("#{activity} DESC, id DESC"))
        .pluck(:ip_address)
        .each do |raw|
          addr = raw.is_a?(IPAddr) ? raw : IPAddr.new(raw.to_s)
          addr = addr.native if addr.ipv6? && addr.ipv4_mapped?
          next unless self.class.acceptable?(addr)
          next if ::DiscourseVetter::IpFilter.allowlisted?(addr)
          next if staff.any? { |s| s.family == addr.family && addr.include?(s) }

          key = self.class.canonical(addr)
          keys << key if key && keys.exclude?(key)
          break if keys.size >= SiteSetting.vetter_cloudflare_max_items
        end
      keys
    end

    private

    def sync_once(manual:)
      # Built before any request: if this fails, nothing is sent at all.
      wanted = desired
      wanted_set = wanted.to_set

      list_id = find_list_id
      remote = list_items(list_id)
      guard_foreign!(remote)

      present = remote.filter_map { |item| self.class.canonical(item["ip"]) }.to_set
      own = remote.select { |item| item["comment"] == comment }
      to_add = wanted.reject { |key| present.include?(key) }
      to_remove = own.reject { |item| wanted_set.include?(self.class.canonical(item["ip"])) }

      if !manual && to_remove.size > BRAKE_MIN && to_remove.size * 2 > own.size
        raise Paused,
              I18n.t(
                "discourse_vetter.cloudflare.paused",
                remove: to_remove.size,
                total: own.size,
                add: to_add.size,
              )
      end

      add_items(list_id, to_add)
      delete_items(list_id, to_remove.map { |item| item["id"] })

      count = own.size - to_remove.size + to_add.size
      record(ok: true, action: "sync", items: count, added: to_add.size, removed: to_remove.size)
      { added: to_add.size, removed: to_remove.size, items: count }
    rescue Paused => e
      record(ok: false, action: "sync", notice: e.message)
      :paused
    rescue StandardError => e
      record_error(e)
      :error
    end

    def guard_foreign!(remote)
      return if remote.all? { |item| item["comment"].to_s.start_with?(COMMENT_PREFIX) }
      raise Error, I18n.t("discourse_vetter.cloudflare.foreign_items")
    end

    def find_list_id
      name = SiteSetting.vetter_cloudflare_list_name.to_s.strip
      lists = request(:get, "/accounts/#{account}/rules/lists")["result"] || []
      list = lists.find { |l| l["name"] == name && l["kind"] == "ip" }
      raise Error, I18n.t("discourse_vetter.cloudflare.list_missing", name: name) unless list
      list["id"]
    end

    def list_items(list_id)
      items = []
      cursor = nil
      loop do
        query = { per_page: PAGE }
        query[:cursor] = cursor if cursor
        data = request(:get, "/accounts/#{account}/rules/lists/#{list_id}/items", query: query)
        items.concat(data["result"] || [])
        cursor = data.dig("result_info", "cursors", "after")
        break if cursor.blank?
      end
      items
    end

    def add_items(list_id, keys)
      keys.each_slice(BATCH) do |batch|
        body = batch.map { |ip| { ip: ip, comment: comment } }
        data = request(:post, "/accounts/#{account}/rules/lists/#{list_id}/items", body: body)
        wait_for(data.dig("result", "operation_id"))
      end
    end

    def delete_items(list_id, ids)
      ids.each_slice(BATCH) do |batch|
        body = { items: batch.map { |id| { id: id } } }
        data = request(:delete, "/accounts/#{account}/rules/lists/#{list_id}/items", body: body)
        wait_for(data.dig("result", "operation_id"))
      end
    end

    # List writes are asynchronous; Cloudflare allows one pending operation
    # per account, so each must finish before the next starts.
    def wait_for(operation_id)
      return if operation_id.blank?

      POLL_TRIES.times do
        data = request(:get, "/accounts/#{account}/rules/lists/bulk_operations/#{operation_id}")
        case data.dig("result", "status")
        when "completed"
          return
        when "failed"
          raise Error, "Cloudflare list update failed: #{data.dig("result", "error")}"
        end
        pause(1)
      end
      raise Error, "Cloudflare list update did not finish in time"
    end

    # One API call, retried on 429 and 5xx. Error messages never include the
    # token or request headers.
    def request(method, path, query: nil, body: nil)
      tries = 0
      loop do
        tries += 1
        response =
          Http.request(
            method.to_s.downcase.to_sym,
            "#{API}#{path}",
            query: query,
            body: body&.to_json,
            headers: {
              "Authorization" => "Bearer #{SiteSetting.vetter_cloudflare_api_token}",
              "Content-Type" => "application/json",
              "Accept" => "application/json",
            },
            timeout: TIMEOUT,
          )

        if (response.status == 429 || response.status >= 500) && tries < MAX_TRIES
          wait = response.headers["Retry-After"].to_i
          pause(wait.positive? ? [wait, 30].min : 2**tries)
          next
        end

        data = JSON.parse(response.body.presence || "{}")
        return data if response.status.between?(200, 299) && data["success"] != false

        message = Array(data["errors"]).map { |e| e["message"] }.compact.join("; ")
        raise Error,
              "Cloudflare returned HTTP #{response.status}#{message.present? ? ": #{message}" : ""}"
      end
    rescue JSON::ParserError
      raise Error, "Cloudflare returned an unreadable response"
    rescue Http::Error, FinalDestination::SSRFError => e
      name = e.is_a?(Http::Error) ? e.message.split(":").first : e.class.name.demodulize
      raise Error, "Could not reach Cloudflare (#{name})"
    end

    def pause(seconds)
      sleep(seconds)
    end

    def account
      SiteSetting.vetter_cloudflare_account_id.to_s.strip
    end

    def record(**fields)
      Discourse.redis.set(STATUS_KEY, fields.merge(at: Time.zone.now.iso8601).to_json)
    end

    def record_error(error, action: "sync")
      message = error.is_a?(Error) ? error.message : "Unexpected error (#{error.class.name})"
      Rails.logger.warn("[discourse-vetter] Cloudflare #{action}: #{message}")
      previous = self.class.status
      record(ok: false, action: action, error: message, items: previous["items"])
    end

    def release_lock(token)
      Discourse.redis.del(LOCK_KEY) if Discourse.redis.get(LOCK_KEY) == token
    rescue StandardError
      nil
    end
  end
end
