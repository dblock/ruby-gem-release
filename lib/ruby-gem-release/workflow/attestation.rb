# frozen_string_literal: true

require 'digest'
require 'fileutils'

module RubyGemRelease
  module Workflow
    # Lists the files and container images a release publishes as attestation subjects, in the
    # checksums format that `actions/attest` reads, and checks during publication that what is
    # about to be published is exactly what was attested. An image is named `registry/repository`,
    # with the digest of the index that the registry will hold.
    class Attestation
      FILE = 'release-attestation-subjects.txt'
      NAME = /\A\S+\z/
      LINE = /\A(\h{64})  (\S+)\z/
      # The copy of the retained SBOM that `actions/attest` signs. The path is fixed, since an empty
      # `sbom-path` would silently sign provenance instead.
      SBOM_FILE = 'release-attestation-sbom.json'
      # Each kind with its name and the variable that holds the URL of its attestation.
      LABELS = {
        'build-provenance' => ['build provenance', 'RELEASE_ATTESTATION_URL'],
        'sbom' => %w[SBOM RELEASE_SBOM_ATTESTATION_URL]
      }.freeze
      KINDS = LABELS.keys.freeze

      # The most subjects that `actions/attest` accepts in one attestation.
      LIMIT = 1024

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
        File.join(directory, FILE)
      end

      def sbom_path
        File.join(directory, SBOM_FILE)
      end

      # Writes one `SHA256  NAME` line per file, named as it is published, then one per image,
      # and copies the SBOM to the path that is signed.
      def write!(paths, images: {}, sbom: nil)
        subjects = subjects(paths, images)
        raise "The release has #{subjects.size} attestation subjects, but one attestation holds at most #{LIMIT}." if subjects.size > LIMIT

        copy_sbom(sbom)
        File.write(path, subjects.map { |name, digest| "#{digest}  #{name}\n" }.join)
        puts "Attestation subjects (#{subjects.size}):"
        subjects.each { |name, digest| puts "  #{name} sha256:#{digest}" }
        path
      end

      # True when this attempt attested the release files before publication.
      def attested?
        !kinds('RELEASE_ATTESTATIONS').empty?
      end

      # Fails before anything is published when the attestation step made no attestation of a requested kind.
      def check_requested!
        missing = kinds('INPUT_ATTESTATIONS') - kinds('RELEASE_ATTESTATIONS')
        raise "attestations asks for #{missing.join(' and ')}, but the attestation step produced no such attestation. Nothing was published." unless missing.empty?
      end

      # Fails before anything is published unless the files and images match the attested subjects exactly.
      def verify!(paths, images: {})
        return unless attested?

        attested = read
        current = subjects(paths, images)
        raise "The release differs from the attested subjects: #{difference(attested, current).join(', ')}. Nothing was published." unless attested == current

        puts "Publishing #{contents(paths, images)} with #{attestations.join(' and ')}."
      end

      private

      def directory
        directory = @provider.directory
        raise 'Attestation requires a release data directory, such as RUNNER_TEMP.' if directory.to_s.empty?

        directory
      end

      # Removes the copy of an earlier attempt first, so that it is never signed for this release.
      def copy_sbom(sbom)
        FileUtils.rm_f(sbom_path)
        raise 'attestations asks for sbom, but the release has no SBOM.' if sbom.nil? && kinds('INPUT_ATTESTATIONS').include?('sbom')

        FileUtils.copy_file(sbom, sbom_path) if sbom
      end

      def attestations
        kinds('RELEASE_ATTESTATIONS').map do |kind|
          name, variable = LABELS.fetch(kind)
          url = @provider.fetch(variable, '')
          ["#{name} attestation", *([url] unless url.empty?)].join(' ')
        end
      end

      def kinds(variable)
        self.class.kinds(@provider.fetch(variable, ''))
      end

      def contents(paths, images)
        files = paths.one? ? '1 file' : "#{paths.size} files"
        return files if images.empty?

        images.one? ? "#{files} and 1 image" : "#{files} and #{images.size} images"
      end

      def subjects(paths, images)
        raise ArgumentError, 'Attestation requires at least one file.' if paths.empty?

        check_names!(paths.map { |file| File.basename(file) })
        paths.to_h { |file| [File.basename(file), Digest::SHA256.file(file).hexdigest] }.merge(images)
      end

      # The checksums format separates names at whitespace, so names must have none.
      def check_names!(names)
        unusable = names.grep_v(NAME)
        raise "Attestation subjects must have names without whitespace: #{unusable.map(&:inspect).join(', ')}." unless unusable.empty?

        duplicates = names.select { |name| names.count(name) > 1 }.uniq
        raise "Attestation subjects must have distinct file names: #{duplicates.join(', ')}." unless duplicates.empty?
      end

      def read
        raise "The attestation subjects are missing: #{path}." unless File.file?(path)

        File.readlines(path, chomp: true).to_h do |line|
          match = LINE.match(line) || raise("The attestation subjects are invalid: #{line.inspect}.")
          [match[2], match[1]]
        end
      end

      def difference(attested, current)
        (attested.keys | current.keys).sort.reject { |name| attested[name] == current[name] }
      end
    end
  end
end
