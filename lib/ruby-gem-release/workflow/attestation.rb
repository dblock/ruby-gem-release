# frozen_string_literal: true

require 'digest'

module RubyGemRelease
  module Workflow
    # Lists the files a release publishes as build provenance attestation subjects, in the
    # checksums format that `actions/attest` reads, and checks during publication that the
    # files about to be published are exactly the attested ones.
    class Attestation
      FILE = 'release-attestation-subjects.txt'
      NAME = /\A\S+\z/
      LINE = /\A(\h{64})  (\S+)\z/
      KINDS = %w[build-provenance].freeze

      # The attestation kinds in a space- or comma-separated list, such as the attestations input.
      def self.kinds(value)
        kinds = value.to_s.split(/[\s,]+/).reject(&:empty?)
        unknown = kinds - KINDS
        raise ArgumentError, "unknown attestation kinds: #{unknown.join(', ')}; use #{KINDS.join(', ')}" unless unknown.empty?

        kinds.uniq
      end

      def initialize(provider:)
        @provider = provider
      end

      def path
        directory = @provider.directory
        raise 'Build provenance attestation requires a release data directory, such as RUNNER_TEMP' if directory.to_s.empty?

        File.join(directory, FILE)
      end

      # Writes one `SHA256  NAME` line per file, named as it is published.
      def write!(paths)
        subjects = subjects(paths)
        File.write(path, subjects.map { |name, digest| "#{digest}  #{name}\n" }.join)
        puts "Build provenance attestation subjects (#{subjects.size}):"
        subjects.each { |name, digest| puts "  #{name} sha256:#{digest}" }
        path
      end

      # True when this attempt attested the build provenance of the release files before publication.
      def attested?
        self.class.kinds(@provider.fetch('RELEASE_ATTESTATIONS', '')).include?('build-provenance')
      end

      # Fails before anything is published unless the files match the attested subjects exactly.
      def verify!(paths)
        return unless attested?

        attested = read
        current = subjects(paths)
        raise "Release files differ from the attested build provenance subjects: #{difference(attested, current).join(', ')}" unless attested == current

        url = @provider.fetch('RELEASE_ATTESTATION_URL', '')
        puts "Publishing #{current.size} files with build provenance attestation#{" #{url}" unless url.empty?}."
      end

      private

      def subjects(paths)
        raise ArgumentError, 'Build provenance attestation requires at least one file' if paths.empty?

        check_names!(paths.map { |file| File.basename(file) })
        paths.to_h { |file| [File.basename(file), Digest::SHA256.file(file).hexdigest] }
      end

      # The checksums format separates names at whitespace, so names must have none.
      def check_names!(names)
        unusable = names.grep_v(NAME)
        raise "Attestation subjects must have names without whitespace: #{unusable.map(&:inspect).join(', ')}" unless unusable.empty?

        duplicates = names.select { |name| names.count(name) > 1 }.uniq
        raise "Attestation subjects must have distinct file names: #{duplicates.join(', ')}" unless duplicates.empty?
      end

      def read
        raise "Build provenance attestation subjects are missing: #{path}" unless File.file?(path)

        File.readlines(path, chomp: true).to_h do |line|
          match = LINE.match(line) || raise("Build provenance attestation subjects are invalid: #{line.inspect}")
          [match[2], match[1]]
        end
      end

      def difference(attested, current)
        (attested.keys | current.keys).sort.reject { |name| attested[name] == current[name] }
      end
    end
  end
end
