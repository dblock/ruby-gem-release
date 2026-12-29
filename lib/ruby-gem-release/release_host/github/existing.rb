# frozen_string_literal: true

require 'digest'
require_relative '../../github_api'
require_relative '../../version/components'
require_relative '../../version/channel'

module RubyGemRelease
  module ReleaseHost
    class GitHub
      class Existing
        def initialize(repository:, latest: nil)
          @api = GitHubAPI.new(repository: repository)
          @latest = latest
        end

        # Paths without a matching hosted asset. With replace: false, a hosted asset of the
        # same name and different content raises instead of being listed for replacement.
        def missing(release, paths, replace: true)
          @attributes = @api.get("releases/tags/#{Version::Channel.tag(release.version)}") unless defined?(@attributes)
          return paths unless @attributes

          validate_release(release)
          paths.reject { |path| matching_asset?(path, replace: replace) }
        end

        def exists?
          !@attributes.nil?
        end

        def url
          @attributes.fetch('html_url')
        end

        # The notes are written only on creation, so notes that a person edited since then stay.
        def changed?(release)
          expected = { 'name' => Version::Channel.tag(release.version), 'draft' => false, 'prerelease' => Version::Components.prerelease?(release.version) }
          expected.any? { |key, value| @attributes[key] != value } || latest_changed?(release)
        end

        private

        def latest_changed?(release)
          return false if @latest.nil?

          latest = @api.get('releases/latest')
          raise 'Latest GitHub Release cannot be verified' if latest && (!latest.is_a?(Hash) || !latest['tag_name'].is_a?(String))

          current = latest && latest['tag_name'] == Version::Channel.tag(release.version)
          @latest != !!current
        end

        def validate_release(release)
          tag = Version::Channel.tag(release.version)
          valid = @attributes.is_a?(Hash) && @attributes['tag_name'] == tag && @attributes['assets'].is_a?(Array)
          raise 'Existing GitHub Release conflicts with the intended release' unless valid
        end

        def matching_asset?(path, replace: true)
          matches = @attributes.fetch('assets').select { |asset| asset['name'] == File.basename(path) }
          raise 'Existing GitHub Release has duplicate asset names' if matches.size > 1
          return false if matches.empty?
          return true if asset_digest(matches.first) == Digest::SHA256.file(path).hexdigest
          return false if replace

          raise "Existing GitHub Release asset #{File.basename(path)} differs from the retained file; refusing to replace it"
        end

        def asset_digest(asset)
          digest = asset['digest']
          return digest.delete_prefix('sha256:') if digest.is_a?(String) && /\Asha256:[0-9a-f]{64}\z/.match?(digest)

          id = asset['id']
          raise 'Existing GitHub asset cannot be verified' unless id.is_a?(Integer) && id.positive?

          Digest::SHA256.hexdigest(@api.download("releases/assets/#{id}"))
        end
      end
    end
  end
end
