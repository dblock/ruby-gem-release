# frozen_string_literal: true

require 'json'
require 'net/http'
require 'openssl'
require 'uri'
require_relative 'archive'

module RubyGemRelease
  class ContainerTarget
    # A user name and a password or token, which never appear in printed forms.
    class Credentials
      attr_reader :username, :password

      def initialize(username, password)
        @username = username
        @password = password
      end

      def inspect
        '#<RubyGemRelease::ContainerTarget::Credentials [REDACTED]>'
      end
      alias to_s inspect
    end

    # One repository of a registry that speaks the OCI distribution protocol. It logs in the way
    # `docker login` does, by answering a 401 challenge. It never follows redirects or retries.
    class Registry
      LOOPBACK = %w[127.0.0.1 localhost].freeze
      MANIFEST_TYPES = [Archive::MANIFEST_TYPE, Archive::INDEX_TYPE, 'application/vnd.docker.distribution.manifest.v2+json',
                        'application/vnd.docker.distribution.manifest.list.v2+json'].freeze
      PAGES = 100
      LINK = /<([^>]*)>((?:\s*;\s*[^;,=\s]+(?:\s*=\s*(?:"[^"]*"|[^;,\s]*))?)*)/
      NEXT = /\brel\s*=\s*(?:"(?:[^"]*\s)?next(?:\s[^"]*)?"|next\b)/i
      FAILED = 'The container registry request failed. Read the registry before retrying.'

      # origin is an https URL, or for tests an http URL of a loopback server.
      def initialize(origin:, repository:, credentials: nil)
        @origin = URI(origin)
        @loopback = @origin.scheme == 'http' && LOOPBACK.include?(@origin.host)
        raise ArgumentError, 'A registry origin must use HTTPS.' unless @origin.scheme == 'https' || @loopback

        @repository = repository
        @credentials = credentials
        @authorization = nil
      end

      def inspect
        "#<#{self.class.name} #{@origin.host}/#{@repository}>"
      end

      # The repository's tags, which are none when it does not exist yet.
      def tags
        tags = []
        url = url_for('tags/list?n=1000')
        PAGES.times do
          names, url = tag_page(url, first: tags.empty?)
          tags.concat(names)
          return tags unless url
        end
        raise Error, "The registry's tag list has too many pages."
      end

      def blob?(digest)
        response = request(Net::HTTP::Head, url_for("blobs/#{digest}"))
        return false if response.code == '404'
        # A registry may redirect to the storage that holds the blob. The redirect is not followed.
        return true if %w[302 307].include?(response.code)

        expect!(response, '200', 'blob lookup')
        true
      end

      def put_blob(blob)
        upload = start_upload
        upload.query = [upload.query, URI.encode_www_form(digest: blob.digest)].compact.join('&')
        expect!(request(Net::HTTP::Put, upload, type: 'application/octet-stream', body: blob.bytes), '201', 'blob upload')
        raise Error, 'The registry does not hold a blob it accepted. Read the registry before retrying.' unless blob?(blob.digest)
      end

      # The digest of the manifest or index at a tag or digest, or nil when there is none.
      def manifest_digest(reference)
        # Registries answer only for accepted types, and another tool may have pushed a Docker manifest.
        response = request(Net::HTTP::Head, url_for("manifests/#{reference}"), accept: MANIFEST_TYPES.join(', '))
        return if response.code == '404'

        expect!(response, '200', 'manifest lookup')
        response['docker-content-digest'] or raise Error, 'The registry reports no manifest digest.'
      end

      def put_manifest(reference, document)
        response = request(Net::HTTP::Put, url_for("manifests/#{reference}"), type: document.media_type, body: document.bytes)
        expect!(response, '201', 'manifest upload')
        reported = response['docker-content-digest']
        raise Error, "The registry stored #{reference} as #{reported}, not #{document.digest}." if reported && reported != document.digest
      end

      private

      # One page of tags and the URL of the next page, if any.
      # Only the first page may be missing, for a repository that does not exist yet.
      def tag_page(url, first:)
        response = request(Net::HTTP::Get, url)
        return [[], nil] if first && response.code == '404'

        expect!(response, '200', 'tag listing')
        [listed(response), next_page(response)]
      end

      def start_upload
        response = request(Net::HTTP::Post, url_for('blobs/uploads/'), type: 'application/octet-stream', body: '')
        expect!(response, '202', 'blob upload start')
        location = response['location'] or raise Error, "The registry's upload response has no location."
        same_origin(location)
      end

      def url_for(path)
        URI.join(@origin, "/v2/#{@repository}/#{path}")
      end

      # A Location or Link must stay on the registry's origin, so a credential never goes elsewhere.
      def same_origin(location)
        url = URI.join(@origin, location)
        return url if url.userinfo.nil? && [url.scheme, url.host, url.port] == [@origin.scheme, @origin.host, @origin.port]

        raise Error, 'The registry returned a location on another origin.'
      rescue URI::Error
        raise Error, 'The registry returned an invalid location.'
      end

      # A next page that cannot be read fails, since a partial tag list could move latest back.
      def next_page(response)
        header = response['link'].to_s
        location, = header.scan(LINK).find { |_, parameters| parameters.match?(NEXT) }
        return same_origin(location) if location
        raise Error, "The registry's tag list link is invalid." if header.match?(NEXT)
      end

      def listed(response)
        tags = JSON.parse(response.body.to_s).fetch('tags')
        return Array(tags).grep(String) if tags.nil? || tags.is_a?(Array)

        raise Error, "The registry's tag list is invalid."
      rescue JSON::ParserError, KeyError, NoMethodError, TypeError
        raise Error, "The registry's tag list is invalid."
      end

      def expect!(response, code, operation)
        raise Error, "The registry #{operation} failed with HTTP #{response.code}." unless response.code == code
      end

      # Sends a request, and once more after answering a challenge.
      def request(kind, url, **)
        response = exchange(build(kind, url, **))
        return response unless response.code == '401'

        @authorization = authorize(response['www-authenticate'])
        exchange(build(kind, url, **))
      end

      def build(kind, url, type: nil, accept: nil, body: nil)
        request = kind.new(url)
        request['user-agent'] = 'ruby-gem-release'
        request['authorization'] = @authorization if @authorization
        request['content-type'] = type if type
        request['accept'] = accept if accept
        request.body = body if body
        request
      end

      def authorize(challenge)
        raise Error, 'The registry refused the request without a challenge.' unless challenge

        scheme, parameters = challenge.split(' ', 2)
        return basic if scheme.to_s.casecmp?('basic')
        return "Bearer #{token(parameters.to_s.scan(/(\w+)="([^"]*)"/).to_h)}" if scheme.to_s.casecmp?('bearer')

        raise Error, "The registry's challenge is neither Bearer nor Basic."
      end

      def basic
        raise Error, 'The registry requires credentials.' unless @credentials

        "Basic #{["#{@credentials.username}:#{@credentials.password}"].pack('m0')}"
      end

      def token(challenge)
        request = Net::HTTP::Get.new(realm(challenge))
        request['user-agent'] = 'ruby-gem-release'
        request['authorization'] = basic if @credentials
        response = exchange(request)
        expect!(response, '200', 'token request')
        parsed_token(response.body)
      end

      def parsed_token(body)
        parsed = JSON.parse(body.to_s)
        token = parsed.is_a?(Hash) ? [parsed['token'], parsed['access_token']].grep(String).find { |value| !value.empty? } : nil
        return token if token&.match?(/\A[\x21-\x7e]+\z/)

        raise Error, "The registry's token response holds no token."
      rescue JSON::ParserError
        # The parse error quotes the response, which can hold a token.
        raise Error, "The registry's token response is invalid.", cause: nil
      end

      def realm(challenge)
        url = URI(challenge.fetch('realm') { raise Error, "The registry's challenge names no realm." })
        raise Error, "The registry's token realm is not HTTPS." unless secure?(url)

        query = { service: challenge['service'], scope: "repository:#{@repository}:pull,push" }.compact
        url.query = [url.query, URI.encode_www_form(query)].compact.join('&')
        url
      rescue URI::Error
        raise Error, "The registry's token realm is invalid."
      end

      def secure?(url)
        url.is_a?(URI::HTTPS) || (@loopback && url.is_a?(URI::HTTP) && LOOPBACK.include?(url.host))
      end

      def exchange(request)
        url = request.uri
        # A nil proxy address keeps environment proxies from seeing the credentials.
        http = Net::HTTP.new(url.hostname, url.port, nil)
        http.use_ssl = url.scheme == 'https'
        http.max_retries = 0
        http.open_timeout = 10
        http.read_timeout = http.write_timeout = 600
        http.start { |connection| connection.request(request) }
      rescue StandardError
        # The cause can name the URL or a header, so it is dropped.
        raise Error, FAILED, cause: nil
      end
    end
  end
end
