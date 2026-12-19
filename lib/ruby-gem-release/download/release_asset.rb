# frozen_string_literal: true

require_relative '../download'

module RubyGemRelease
  class Download
    # Every uploaded asset of this repository's published release `tag:` whose name
    # matches `name:`, a name or a glob.
    class ReleaseAsset < Download
      attr_reader :tag, :name

      def initialize(tag:, name:, into:)
        raise ArgumentError, 'download tag: must be a tag' unless tag?(tag)

        @tag = tag.dup.freeze
        @name = checked_pattern(name, 'name:')
        super(into: into)
      end

      def download(fetcher, writer)
        assets = fetcher.release_assets(tag) { |asset| Download.match?(name, asset) }
        raise "No asset of release #{tag} matches #{name}" if assets.empty?

        assets.map { |asset, bytes| write(writer, asset, bytes) }
      end

      private

      def write(writer, asset, bytes)
        raise "Release asset has an unsafe name: #{asset.inspect}" unless Download.filename?(asset)

        writer.write(into, asset, bytes).tap { puts "Downloaded asset #{asset} of release #{tag} into #{into}." }
      end

      def tag?(tag)
        tag.is_a?(String) && !['', '.', '..'].include?(tag) && !tag.match?(/[[:cntrl:]]/)
      end
    end
  end
end
