# frozen_string_literal: true

require_relative '../container_target/operating_system'
require_relative '../container_target/tags'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # A container image as the SBOM describes it: a component, and one for its operating system and each of its packages.
    class ContainerImage
      # Characters that a part of a package URL keeps. All others are percent-encoded.
      ENCODED = /[^A-Za-z0-9.\-_~:]/n

      # The system is the `OperatingSystem` of the image, or nil without one.
      def initialize(repository, version:, image:, system:)
        @repository = repository
        @version = version
        @image = image
        @system = system
      end

      def component
        { 'type' => 'container', 'bom-ref' => purl || "container/#{@repository}@#{digest}", 'name' => @repository, 'version' => @version,
          'description' => "Container image for #{@image.platform.values.join('/')}", 'purl' => purl }.compact
      end

      def contents
        @system ? [operating_system, *@system.packages.map { |package| package_component(package) }] : []
      end

      private

      # The digest is that of the image for one platform, not of the index that lists every platform.
      def digest
        @digest ||= @image.manifest.digest
      end

      # A prerelease pushes no image, so nothing has this URL.
      def purl
        return unless ContainerTarget::Tags.stable?(@version)

        @purl ||= "pkg:oci/#{encode(@repository.split('/').last)}@#{digest}" \
                  "?arch=#{encode(@image.platform['architecture'])}&repository_url=#{encode(@repository)}"
      end

      # Scanners choose their list of vulnerabilities by this name and version.
      def distribution
        [@system.id, @system.version].compact.join('-')
      end

      def operating_system
        { 'type' => 'operating-system', 'bom-ref' => "os/#{distribution}", 'name' => @system.id, 'version' => @system.version }.compact
      end

      def package_component(package)
        purl = package_url(package)
        component = { 'type' => 'library', 'bom-ref' => purl, 'name' => package.name, 'version' => package.version, 'purl' => purl }
        # A distribution does not promise a valid SPDX expression.
        component['licenses'] = [{ 'license' => { 'name' => package.license } }] if package.license
        component
      end

      # Package URLs of both types have lowercase names and systems.
      def package_url(package)
        url = "pkg:#{package.type}/#{encode(@system.id.downcase)}/#{encode(package.name.downcase)}@#{encode(package.version)}" \
              "?arch=#{encode(package.architecture)}&distro=#{encode(distribution)}"
        package.source ? "#{url}&upstream=#{encode(package.source)}" : url
      end

      def encode(part)
        part.b.gsub(ENCODED) { |character| format('%%%02X', character.ord) }.force_encoding(Encoding::UTF_8)
      end
    end
  end
end
