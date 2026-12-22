# frozen_string_literal: true

require_relative 'archive'
require_relative 'tags'

module RubyGemRelease
  class ContainerTarget
    # Publishes one version's images to one repository. The repository implements tags, blob?,
    # put_blob, manifest_digest, and put_manifest, as ContainerTarget::Registry does.
    class Publication
      def initialize(repository:, images:, version:)
        @repository = repository
        @images = images
        @version = version
        @index = Archive.index(images)
      end

      # Fails when publication would, without writing. A suffixed version does not read the repository.
      def check!
        plan if Tags.stable?(@version)
      end

      # Writes only what the repository lacks: blobs, image manifests, the index, then the tags.
      # Returns the tags the index holds, which is none for a suffixed version.
      def publish!
        return [] unless Tags.stable?(@version)

        plan
        upload
        # Uploads take a while, so decide the tags again from what the repository holds now.
        tags = plan
        tags.each { |tag| put(tag, @index) }
        verify!(tags)
        tags
      end

      private

      # The tags to write. A published version tag is never replaced.
      def plan
        tags = Tags.for(@version, @repository.tags)
        existing = @repository.manifest_digest(@version)
        return tags if existing.nil? || existing == @index.digest

        raise Error, "The tag #{@version} already holds #{existing}, not #{@index.digest}. A published version is never replaced."
      end

      def upload
        @images.flat_map(&:blobs).uniq(&:digest).each { |blob| @repository.put_blob(blob) unless @repository.blob?(blob.digest) }
        @images.map(&:manifest).each { |manifest| put(manifest.digest, manifest) }
        put(@index.digest, @index)
      end

      def put(reference, document)
        @repository.put_manifest(reference, document) unless @repository.manifest_digest(reference) == document.digest
      end

      def verify!(tags)
        lost = tags.reject { |tag| @repository.manifest_digest(tag) == @index.digest }
        return if lost.empty?

        raise Error, "The tag #{lost.first} does not hold #{@index.digest} after it was written. Read the registry before retrying."
      end
    end
  end
end
