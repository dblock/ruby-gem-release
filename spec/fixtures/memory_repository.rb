# frozen_string_literal: true

# A container repository in memory that records what it is asked to write.
class MemoryRepository
  attr_reader :blobs, :manifests, :writes
  # drop: a tag whose writes are lost. concurrent: tags another release adds during the uploads.
  attr_accessor :drop, :concurrent

  def initialize(manifests = {})
    @blobs = {}
    @manifests = manifests.dup
    @writes = []
    @concurrent = {}
  end

  def tags
    manifests.keys.grep_v(/\Asha256:/)
  end

  def blob?(digest)
    blobs.key?(digest)
  end

  def put_blob(blob)
    writes << "blob #{blob.digest}"
    blobs[blob.digest] = blob.bytes
  end

  def manifest_digest(reference)
    manifests[reference]
  end

  def put_manifest(reference, document)
    writes << "manifest #{reference}"
    manifests.merge!(concurrent)
    manifests[reference] = document.digest unless reference == drop
  end
end
