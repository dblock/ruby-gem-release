# frozen_string_literal: true

require 'tmpdir'
require_relative 'sbom'

module RubyGemRelease
  # An SBOM that the release generates from the built gems, the lockfile, and the container images, set with
  # `sbom: { generate: :cyclonedx }`. `include:` adds CycloneDX files of the project. Nothing is written into the
  # repository. The bytes depend only on the release commit, the lockfile, the images, the included files, and the generator.
  class GeneratedSbom < Sbom
    FORMATS = %w[cyclonedx].freeze
    # A release has one generated SBOM, so its name needs no gem name.
    NAME = 'sbom.cdx.json'
    ALTERNATIVE = 'set sbom to the path of an SBOM that your project builds.'
    private_constant :ALTERNATIVE

    # Whether these are settings of a generated SBOM: the format, and optionally the files to include.
    def self.settings?(settings)
      return false unless settings.is_a?(Hash) && (settings.keys - [:include]) == [:generate] && FORMATS.include?(settings[:generate].to_s)

      files = settings.fetch(:include, [])
      files.is_a?(Array) && files.all?(String)
    end

    # The containers are those that the release publishes, or nil.
    def initialize(settings, containers: nil, **)
      raise ArgumentError, "sbom must be a path, such as 'pkg/example.spdx.json', or { generate: :cyclonedx }, which can have an include: list of paths." unless self.class.settings?(settings)

      @containers = containers
      @included = IncludedFiles.new(settings[:include]) unless settings.fetch(:include, []).empty?
      super(NAME, **)
    end

    def generated?
      true
    end

    # The packages are the paths of the built gems. The first one is the subject of the SBOM.
    # A gem that the release does not publish to RubyGems has no package URL.
    def describe(packages, registry: true)
      @packages = packages
      @registry = registry
      self
    end

    # Writes the checked SBOM into the directory. The files are the release assets, which can be images.
    def write!(directory, files)
      raise "A release asset has the name of the generated SBOM: #{name}." if files.any? { |file| File.basename(file) == name }

      path = File.join(directory, name)
      images = @containers ? @containers.images(files) : []
      File.binwrite(path, CycloneDX.new(@packages, root: @root, images: images, included: @included&.read(@root), registry: @registry).generate)
      check_document!(path, name)
      path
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
        yield write!(temporary, [])
      end
    end
  end
end

require_relative 'generated_sbom/container_images'
require_relative 'generated_sbom/dependencies'
require_relative 'generated_sbom/included_files'
require_relative 'generated_sbom/cyclone_dx'
