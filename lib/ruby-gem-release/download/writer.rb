# frozen_string_literal: true

require 'digest'
require 'fileutils'
require_relative '../download'

module RubyGemRelease
  class Download
    # Internal: used by `Downloads` and the `Download` subclasses. Writes downloaded files under the repository root. Files never overwrite each
    # other, and their total size is bounded.
    class Writer
      def initialize(root:, limit:)
        @root = root
        @limit = limit
        @total = 0
      end

      # Writes a new file at into/relative and returns its path, size, and SHA-256.
      def write(into, relative, bytes)
        @total += bytes.bytesize
        raise 'Downloads exceed the total download limit' if @total > @limit

        path = File.join(@root, into, relative)
        FileUtils.mkdir_p(File.dirname(path))
        File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::BINARY) { |file| file.write(bytes) }
        { 'path' => File.join(into, relative), 'size' => bytes.bytesize, 'sha256' => Digest::SHA256.hexdigest(bytes) }
      rescue Errno::EEXIST, Errno::ENOTDIR
        raise "Downloads collide at #{File.join(into, relative)}"
      end

      def directory(into, relative)
        FileUtils.mkdir_p(File.join(@root, into, relative))
      rescue Errno::EEXIST, Errno::ENOTDIR
        raise "Downloads collide at #{File.join(into, relative)}"
      end
    end
  end
end
