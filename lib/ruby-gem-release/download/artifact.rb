# frozen_string_literal: true

require_relative '../download'
require_relative 'zip'

module RubyGemRelease
  class Download
    # Every artifact of the current GitHub Actions run whose name matches `name:`, a
    # name or a glob, each ZIP extracted into `into:`. The workflow's own recovery
    # artifacts never match.
    class Artifact < Download
      RESERVED = /\A(?:dry-run-)?release-gem-/

      attr_reader :name

      def initialize(name:, into:)
        @name = checked_pattern(name, 'name:')
        super(into: into)
      end

      def download(fetcher, writer)
        artifacts = fetcher.artifacts { |artifact| !RESERVED.match?(artifact) && Download.match?(name, artifact) }
        raise "No artifact of this run matches #{name}" if artifacts.empty?

        artifacts.flat_map do |artifact, bytes|
          extract(writer, artifact, bytes).tap { puts "Downloaded artifact #{artifact} into #{into}." }
        end
      end

      private

      def extract(writer, artifact, bytes)
        files = []
        Zip.each_entry(bytes, limit: LIMIT) do |zipped|
          relative = safe_entry_name(artifact, zipped.name)
          raise "Artifact #{artifact} contains a file that isn't a regular file: #{zipped.name}" if Zip.special?(zipped)
          next writer.directory(into, relative) if zipped.directory

          files << writer.write(into, relative, zipped.data)
        end
        files
      rescue ArgumentError => e
        raise "Artifact #{artifact} is not a valid ZIP: #{e.message}"
      end

      def safe_entry_name(artifact, entry)
        parts = entry.delete_suffix('/').split('/', -1)
        unsafe = entry.start_with?('/') || entry.match?(/\\|[[:cntrl:]]|\A[A-Za-z]:/) || parts.empty? || parts.any? { |part| unsafe_part?(part) }
        raise "Artifact #{artifact} has an unsafe file path: #{entry.inspect}" if unsafe

        parts.join('/')
      end
    end
  end
end
