# frozen_string_literal: true

require 'rubygems/package'
require 'rubygems/name_tuple'
require 'digest'
require 'json'

module RubyGemRelease
  module Package
    class Prebuilt
      attr_reader :version

      def self.from_manifest(manifest:, name:, version:, platform: 'ruby', audit: nil)
        metadata = JSON.parse(File.read(manifest))
        raise 'Manifest metadata differs from expectations' unless metadata.is_a?(Hash) && metadata.values_at('name', 'version', 'platform') == [name, version, platform]

        filename = "#{Gem::NameTuple.new(name, Gem::Version.new(version), platform).full_name}.gem"
        raise ArgumentError, 'Unsafe artifact filename' unless /\A[A-Za-z0-9][A-Za-z0-9_.-]*\.gem\z/.match?(filename)

        new(path: File.expand_path(filename, File.dirname(manifest)), sha256: metadata.fetch('sha256'),
            name: name, version: version, platform: platform, audit: audit)
      end

      def initialize(path:, sha256:, name:, version:, platform: 'ruby', audit: nil)
        raise ArgumentError, 'sha256 must be a lowercase SHA256 digest' unless sha256.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(sha256)
        raise ArgumentError, 'path must name an archive' unless path.is_a?(String) && !path.empty?

        @path = File.expand_path(path)
        @sha256 = sha256
        @name = name
        @version = version
        @platform = platform
        @audit = audit
      end

      # The archive may be downloaded during the release, so it must exist only once it is used.
      def artifact(release)
        raise 'Package version does not match release' unless @version == release.version
        raise "Prebuilt archive is missing: #{@path}" unless File.file?(@path)

        verify_checksum!

        spec = Gem::Package.new(@path).spec
        verify_identity!(spec)
        raise 'Prebuilt artifact filename must match its identity' unless File.basename(@path) == spec.file_name

        @audit&.verify!(@path)
        @path
      end

      def build!(release)
        artifact(release)
      end

      def artifacts(release)
        [artifact(release)]
      end

      def built?(release)
        return false unless File.file?(@path)

        artifact(release)
        true
      end

      private

      def verify_checksum!
        raise 'Prebuilt artifact changed; refusing publication' unless Digest::SHA256.file(@path).hexdigest == @sha256
      end

      def verify_identity!(spec)
        raise 'Prebuilt artifact identity differs from expectations' unless [spec.name, spec.version.to_s, spec.platform.to_s] == [@name, @version, @platform]
      end
    end
  end
end
