# frozen_string_literal: true

require_relative 'container_image'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # What the container images of a release add to its SBOM. Images can share packages, which are listed once.
    class ContainerImages
      # Each image is the repository name, the file name, and the image that was read from it.
      # Several repositories can take one image file, whose packages are then read once.
      def initialize(images, version:)
        systems = images.uniq { |_, file, _| file }.to_h { |_, file, image| [file, ContainerTarget::OperatingSystem.read(image, file)] }
        @images = images.map { |repository, file, image| ContainerImage.new(repository, version: version, image: image, system: systems[file]) }
      end

      # The references of the images, which the main component depends on.
      def references
        references_of(@images.map(&:component))
      end

      def components
        @images.flat_map { |image| [image.component, *image.contents] }.uniq { |component| component['bom-ref'] }.sort_by { |component| component['bom-ref'] }
      end

      # Each image depends on its operating system and packages. The databases do not say reliably what these need.
      def dependencies
        needed = @images.to_h { |image| [image.component['bom-ref'], references_of(image.contents)] }
        references_of(components).map { |reference| { 'ref' => reference, 'dependsOn' => needed.fetch(reference, []) } }
      end

      private

      def references_of(components)
        components.map { |component| component['bom-ref'] }.uniq.sort
      end
    end
  end
end
