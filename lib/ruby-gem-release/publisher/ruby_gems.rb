# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'open3'
require 'rubygems/package'
require 'json'
require 'digest'
require_relative '../publisher'
require_relative '../workflow/ruby_gems_credentials'

module RubyGemRelease
  class Publisher
    class RubyGems < Publisher
      attr_reader :verification_attempts, :verification_delay_seconds

      # `verify_visible!` looks for the exact gems on RubyGems up to `verification_attempts` times,
      # `verification_delay_seconds` seconds apart, because the registry can serve a new version a little later.
      def initialize(verification_attempts: 6, verification_delay_seconds: 5)
        super()
        @verification_attempts = checked_bound(verification_attempts, 'verification_attempts', 1..60)
        @verification_delay_seconds = checked_bound(verification_delay_seconds, 'verification_delay_seconds', 0..60)
      end

      def authenticate!(provider:)
        return unless provider.fetch('RELEASE_AUTH_MODE', '') == authentication

        Workflow::RubyGemsCredentials.new(owner: provider.fetch('RUBYGEMS_OWNER_ID', ''), provider: provider).configure!
      end

      def authentication
        'rubygems'
      end

      def publish!(release, package:)
        return publish_collection!(release, package) if package.respond_to?(:packages)

        path = package.artifact(release)
        return if published?(release, package: package)

        push(path, release: release, package: package)
      end

      # Runs last, after the Git push and host. Looks again only while a gem is missing, and warns
      # instead of failing when it is still missing after the last look; a different checksum or a failed lookup raises.
      def verify_visible!(release, package:)
        visible = (1..verification_attempts).any? do |attempt|
          Kernel.sleep(verification_delay_seconds) if attempt > 1
          published?(release, package: package)
        end
        return puts("RubyGems shows version #{release.version}.") if visible

        warn "#{'::warning::' if ENV['GITHUB_ACTIONS'] == 'true'}RubyGems doesn't show version #{release.version} after #{verification_attempts} checks. " \
             'It may still be processing; check it later instead of publishing again.'
      end

      def published?(release, package:)
        return publication_states(release, package).all?(&:last) if package.respond_to?(:packages)

        path = package.artifact(release)
        spec = Gem::Package.new(path).spec
        raise 'Package version does not match release' unless spec.version.to_s == release.version

        matching_publication?(spec, path)
      end

      private

      def publish_collection!(release, collection)
        publication_states(release, collection).each do |package, published|
          publish!(release, package: package) unless published
        end
      end

      def publication_states(release, collection)
        collection.artifacts(release)
        collection.packages.map { |package| [package, published?(release, package: package)] }
      end

      def matching_publication?(spec, path)
        response = version_response(spec)
        return false if response.code == '404'
        raise "Cannot verify RubyGems publication (HTTP #{response.code})" unless response.code == '200'

        metadata = JSON.parse(response.body)
        checksum = metadata['sha'] if metadata.is_a?(Hash)
        raise 'Published gem checksum differs or is unavailable; refusing to republish, see RELEASING.md for recovery' unless checksum == Digest::SHA256.file(path).hexdigest

        true
      end

      def push(path, release:, package:)
        output, error, status = Open3.capture3(Gem.ruby, '-S', 'gem', 'push', path)
        raise "Publisher command failed: #{error.strip}\n#{output.strip}" unless status.success? || published?(release, package: package)

        output
      end

      def checked_bound(value, name, range)
        raise ArgumentError, "#{name} must be an integer from #{range.min} to #{range.max}" unless value.is_a?(Integer) && range.cover?(value)

        value
      end

      def version_response(spec)
        uri = version_uri(spec)
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 30, max_retries: 0) { |http| http.get(uri.request_uri) }
      rescue Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError => e
        raise "Cannot check RubyGems for #{spec.full_name}: #{e.message}; verify connectivity before retrying"
      end

      def version_uri(spec)
        uri = URI("https://rubygems.org/api/v2/rubygems/#{URI.encode_www_form_component(spec.name)}/versions/#{URI.encode_www_form_component(spec.version.to_s)}.json")
        uri.query = URI.encode_www_form(platform: spec.platform.to_s)
        uri
      end
    end
  end
end
