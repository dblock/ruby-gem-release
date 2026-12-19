# frozen_string_literal: true

require 'digest'
require 'uri'
require_relative '../download'

module RubyGemRelease
  class Download
    # One HTTPS file, saved as `name:`, which defaults to the last segment of the URL
    # path. The download fails unless its SHA-256 equals `sha256:`.
    class URL < Download
      attr_reader :url, :sha256, :name

      def initialize(url:, sha256:, into:, name: nil)
        @url = checked_url(url)
        @sha256 = checked_sha256(sha256)
        @name = (name || URI(@url).path.split('/').last).to_s.freeze
        raise ArgumentError, "download name: must be a file name; set it when the URL path doesn't end in one" unless Download.filename?(@name)

        super(into: into)
      end

      def download(fetcher, writer)
        bytes = fetcher.url(url)
        raise "Download #{name} has a different SHA-256 than its sha256:" unless Digest::SHA256.hexdigest(bytes) == sha256

        [writer.write(into, name, bytes).tap { puts "Downloaded #{name} into #{into}." }]
      end

      private

      def checked_sha256(sha256)
        raise ArgumentError, 'download sha256: must be 64 hexadecimal digits' unless sha256.is_a?(String) && sha256.match?(/\A\h{64}\z/)

        sha256.downcase.freeze
      end

      def checked_url(url)
        uri = URI.parse(url) if url.is_a?(String)
        valid = uri.is_a?(URI::HTTPS) && !uri.host.to_s.empty? && uri.userinfo.nil? && uri.fragment.nil?
        raise ArgumentError, 'download url: must be an HTTPS URL without credentials or a fragment' unless valid

        url.dup.freeze
      rescue URI::InvalidURIError
        raise ArgumentError, 'download url: must be an HTTPS URL without credentials or a fragment'
      end
    end
  end
end
