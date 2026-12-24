# frozen_string_literal: true

require_relative 'attestation'

module RubyGemRelease
  module Workflow
    # The files that a workflow publishes, and their attestations.
    module LifecycleFiles
      # Every file the release publishes: the package archives, then any release assets, SBOM, and inventory.
      def attestation_subjects(release)
        package_paths(release) + (release_files ? release_files.artifacts(release) : [])
      end

      # The retained SBOM that the SBOM attestation signs, or nil.
      def attestation_sbom(release)
        @sbom&.retained(release_files.artifacts(release))
      end

      # The image index digest that each container repository will hold, by repository name.
      def attestation_images(release)
        @containers ? @containers.digests(release, container_files(release)) : {}
      end

      private

      def package_paths(release)
        @package.respond_to?(:artifacts) ? @package.artifacts(release) : [@package.artifact(release)]
      end

      # An SBOM without assets: keeps its own retained copy, and is hosted like the assets.
      def release_files
        @assets || @sbom
      end

      # The verified retained assets, never a rebuild.
      def container_files(release)
        @assets.artifacts(release).reject { |path| path.end_with?('.assets.json') || File.basename(path) == @sbom&.name }
      end

      # Custom host receives assets only when they, or an SBOM, are configured.
      def host_options
        release_files ? { assets: release_files } : {}
      end

      # Every requested attestation must exist, and the files and images about to be published must be the attested ones.
      def check_attestation!(ctx)
        attestation = Attestation.new(provider: @provider)
        attestation.check_requested!
        attestation.verify!(attestation_subjects(ctx.release), images: attestation_images(ctx.release)) if attestation.attested?
      end
    end
  end
end
