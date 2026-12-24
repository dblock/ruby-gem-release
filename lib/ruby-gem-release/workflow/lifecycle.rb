# frozen_string_literal: true

require 'rubygems/package'
require_relative '../tasks'
require_relative '../assets'
require_relative '../container_publisher'
require_relative '../downloads'
require_relative '../sbom'
require_relative '../generated_sbom'
require_relative 'lifecycle_hooks'
require_relative 'lifecycle_files'

module RubyGemRelease
  module Workflow
    # Shared hook registration, task installation, and publication checks.
    # Including workflows set @package, @publisher, @provider, @assets, and
    # @download, configure @containers with configure_containers!, and define install_callbacks, validate_release, and prepare_publication.
    module Lifecycle
      include LifecycleFiles

      # The container repositories the release publishes to, or nil.
      attr_reader :containers

      # The SBOM that the release publishes, or nil.
      attr_reader :sbom

      def before(stage, &)
        hooks.register(:before, stage, &)
        self
      end

      def after(stage, &)
        hooks.register(:after, stage, &)
        self
      end

      def run_stage(stage, context, **, &)
        hooks.run(stage, context, **, &)
      end

      # Puts back the files that an uncommitted release edited.
      def restore_release!
        @git.restore_release! if @git.respond_to?(:restore_release!)
      end

      def failure_details(error)
        hooks.failure_details(error)
      end

      def hooks?(stage)
        hooks.registered?(stage)
      end

      def install_tasks
        Tasks.install(workflow: self, package: @package, publisher: @publisher, provider: @provider) do |tasks|
          install_callbacks(tasks)
        end
      end

      def preserve!(context)
        run_stage(:preserve, context) { prepare_publication(context) }
      end

      def published?(release)
        @package.respond_to?(:built?) && @package.built?(release) && @publisher.published?(release, package: @package)
      end

      private

      def hooks
        @hooks ||= LifecycleHooks.new
      end

      # Configures downloads first, since they make the asset package command optional.
      def configure_files!(assets, download, containers, sbom)
        @download = download.is_a?(Array) ? Downloads.new(download, directory: @provider.directory) : download
        raise ArgumentError, 'download must be an array of RubyGemRelease::Download entries or implement fetch!' unless @download.nil? || @download.respond_to?(:fetch!)

        @assets = assets
        check_assets! if assets
        configure_containers!(containers)
        configure_sbom!(sbom)
      end

      def configure_sbom!(sbom)
        return if sbom.nil?
        raise ArgumentError, 'sbom requires host:, because the SBOM is attached to the hosted release.' unless @host

        @sbom = (sbom.is_a?(Hash) ? GeneratedSbom : Sbom).new(sbom, directory: @provider.directory)
        raise ArgumentError, 'sbom: { generate: ... } describes only gems, so a release of assets or container images needs the path of an SBOM that your project builds.' if generated_sbom? && @assets
      end

      def check_assets!
        raise ArgumentError, 'assets must implement build!, artifacts, and package_command' unless %i[build! artifacts package_command].all? { |name| @assets.respond_to?(name) }
        raise ArgumentError, 'assets require a package_command unless download is configured' if @assets.package_command.nil? && @download.nil?
      end

      # Images are release assets that follow the hosted release, so containers need both.
      def configure_containers!(containers)
        return if containers.nil?
        raise ArgumentError, 'containers require host: and assets:.' unless @host && @assets

        @containers = ContainerPublisher.new(containers)
      end

      # Reads the images and registries before the release tag exists.
      def check_containers(ctx)
        return unless @containers

        run_stage(:check_containers, ctx) { @containers.check!(ctx.release, container_files(ctx.release), provider: @provider) }
      end

      def publish_containers(ctx)
        return unless @containers

        run_stage(:publish_containers, ctx) { @containers.publish!(ctx.release, container_files(ctx.release), provider: @provider) }
      end

      # Downloads after the release commit and before any build, so the gem and assets can include the files.
      def download_files(ctx)
        run_stage(:download_files, ctx) { @download.fetch!(ctx.release) } if @download
      end

      # Builds project assets on the commit that will be tagged, after the gem, so their names can be checked against it.
      def build_assets(ctx)
        return unless release_files

        run_stage(:build_assets, ctx) do
          build_release_files(ctx.release)
          attestation_sbom(ctx.release)
        end
      end

      def build_release_files(release)
        paths = package_paths(release)
        release_files.build!(release, name: Gem::Package.new(paths.first).spec.name, reserved: paths.map { |path| File.basename(path) }, **sbom_options(paths))
      end

      # Assets take the SBOM as one of their files, and a generated SBOM reads the built gems.
      def sbom_options(paths)
        return { sbom: @sbom } if @assets && @sbom

        generated_sbom? ? { packages: paths } : {}
      end

      def generated_sbom?
        @sbom.is_a?(GeneratedSbom)
      end

      # Checks last, after the Git push and host, that the registry shows the published gems.
      def verify_registry(ctx)
        @publisher.verify_visible!(ctx.release, package: @package) if @publisher.respond_to?(:verify_visible!)
      end

      def validate_with_hooks(ctx)
        run_stage(:validate, ctx, after_context: -> { ctx.refresh }) do
          raise ArgumentError, 'Release validation failed: callback returned false' if validate_release(ctx) == false
        end
      end
    end
  end
end
