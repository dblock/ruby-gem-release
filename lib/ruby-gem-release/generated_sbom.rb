# frozen_string_literal: true

require 'tmpdir'
require_relative 'sbom'

module RubyGemRelease
  # An SBOM that the release generates from the built gems and the lockfile, set with `sbom: { generate: :cyclonedx }`.
  # Nothing is written into the repository. The bytes depend only on the release commit, the lockfile, and the generator.
  class GeneratedSbom < Sbom
    FORMATS = %w[cyclonedx].freeze
    # A release has one generated SBOM, so its name needs no gem name.
    NAME = 'sbom.cdx.json'
    ALTERNATIVE = 'set sbom to the path of an SBOM that your project builds.'
    private_constant :ALTERNATIVE

    def initialize(settings, **)
      raise ArgumentError, "sbom must be a path, such as 'pkg/example.spdx.json', or { generate: :cyclonedx }, not #{settings.inspect}." unless settings.is_a?(Hash) && settings.keys == [:generate] && FORMATS.include?(settings[:generate].to_s)

      super(NAME, **)
    end

    # The packages are the paths of the built gems. The first one is the subject of the SBOM.
    def build!(release, packages:, **)
      @packages = packages
      super(release, **)
    end

    private

    # The project does not write this file, so the messages do not ask it to.
    def check_document!(path, label)
      raise "The generated SBOM is larger than 16 MiB, the most that can be signed. Instead, #{ALTERNATIVE}" if File.size(path) > LIMIT

      super
    rescue InvalidDocument
      raise "The generated SBOM is not a CycloneDX document that can be signed. Instead, #{ALTERNATIVE}"
    end

    def missing_hint
      remove_hint
    end

    # Checks the document before it is retained, so that one which cannot be signed leaves nothing behind.
    def with_source
      Dir.mktmpdir('ruby-gem-release-sbom-') do |temporary|
        path = File.join(temporary, name)
        File.binwrite(path, CycloneDX.new(@packages, root: @root).generate)
        check_document!(path, name)
        yield path
      end
    end
  end
end

require_relative 'generated_sbom/dependencies'
require_relative 'generated_sbom/cyclone_dx'
