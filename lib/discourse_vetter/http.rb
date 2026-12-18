# frozen_string_literal: true

module DiscourseVetter
  # All outbound requests go through Discourse's FinalDestination::HTTP, which
  # filters internal addresses, enforces TLS verification and applies core's
  # time and size limits. It exists on every supported Discourse version, so
  # this works whether or not the forum still ships Excon.
  module Http
    class Error < StandardError
    end

    METHODS = {
      get: Net::HTTP::Get,
      post: Net::HTTP::Post,
      put: Net::HTTP::Put,
      patch: Net::HTTP::Patch,
      delete: Net::HTTP::Delete,
    }.freeze

    # Response headers, looked up case-insensitively.
    class Headers
      def initialize
        @values = {}
      end

      def []=(name, value)
        @values[name.to_s.downcase] = value
      end

      def [](name)
        @values[name.to_s.downcase]
      end
    end

    Response = Struct.new(:status, :body, :headers)

    # Makes one request and returns a Response.
    # With a block, the body is yielded in chunks instead of being collected,
    # and Response#body is nil. Network failures raise Http::Error.
    def self.request(
      method,
      url,
      query: nil,
      headers: {},
      body: nil,
      timeout: 5,
      max_bytes: nil,
      &on_chunk
    )
      uri = URI.parse(url)
      if query.present?
        uri.query = [uri.query.presence, URI.encode_www_form(query)].compact.join("&")
      end

      http = FinalDestination::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = timeout
      http.read_timeout = timeout
      http.write_timeout = timeout
      # Overall deadline; not every Net::HTTP the forum hands back supports it.
      http.total_timeout = timeout * 2 if http.respond_to?(:total_timeout=)
      # Newer Discourse versions cap response size (5 MB by default); a
      # background job may raise it. Older versions have no cap of their own.
      http.max_body_bytes = max_bytes + 1 if max_bytes && http.respond_to?(:max_body_bytes=)

      req = METHODS.fetch(method).new(uri.request_uri)
      headers.each { |name, value| req[name] = value }
      # Credentials in the URL (https://user:pass@host/...) become HTTP Basic
      # auth, as CrowdSec raw IP lists expect.
      if uri.user.present?
        req.basic_auth(
          URI.decode_uri_component(uri.user),
          URI.decode_uri_component(uri.password.to_s),
        )
      end
      req.body = body if body

      response = Response.new(nil, on_chunk ? nil : +"", Headers.new)
      http.start do |conn|
        conn.request(req) do |res|
          response.status = res.code.to_i
          res.each_header { |name, value| response.headers[name] = value }
          res.read_body { |chunk| on_chunk ? on_chunk.call(chunk) : response.body << chunk }
        end
      end
      response
    rescue StandardError => e
      # Errors raised by Vetter itself (for example from on_chunk) and blocked
      # internal addresses pass through unchanged.
      raise if e.class.name.to_s.start_with?("DiscourseVetter::")
      raise if e.is_a?(FinalDestination::SSRFError)
      # Never echo credentials that may sit in a URL: user:pass@host, or a
      # secret-looking query parameter such as ?token= or &key=.
      message =
        e
          .message
          .to_s
          .gsub(%r{//[^/@\s]+@}, "//")
          .gsub(/([?&](?:[a-z_]*(?:token|key|secret|pass(?:word)?|auth))=)[^&\s]+/i, '\\1[hidden]')
          .truncate(200)
      raise Error, "#{e.class.name.demodulize}: #{message}"
    end
  end
end
