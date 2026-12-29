# frozen_string_literal: true

require_relative 'lifecycle'
require_relative '../publisher/ruby_gems'
require_relative '../release_host/github'
require_relative '../source_control/reviewed_git'

module RubyGemRelease
  module Workflow
    class ReviewedRubyGem
      include Lifecycle

      attr_reader :package, :publisher, :git, :host, :provider, :assets, :download

      def initialize(package:, branches:, notes: nil, provider: ExecutionProvider.current, git: nil,
                     publisher: Publisher::RubyGems.new, host: ReleaseHost::GitHub.new,
                     assets: nil, download: nil, containers: nil, sbom: nil, validate: nil, success: nil, failure: nil)
        @package = package
        @publisher = publisher
        @git = git || SourceControl::ReviewedGit.new(branch: provider.ref.delete_prefix('refs/heads/'), branches: branches, directory: provider.directory)
        @host = host
        @provider = provider
        configure_files!(assets, download, containers, sbom)
        @notes = notes
        @validate = validate
        @success = success
        @failure = failure
      end

      def environment
        Environment.new(provider: @provider, source: @git, unsupported: 'Workflow::ReviewedRubyGem', sbom: @sbom)
      end

      # What preflight checks, as keywords of Preflight. The release pushes nothing.
      def branch_update_checks
        { github_access: @host.is_a?(ReleaseHost::GitHub) ? :release : :none }
      end

      private

      def install_callbacks(tasks)
        tasks.validate { |ctx| validate_with_hooks(ctx) }
        tasks.prepare { |ctx| prepare_release(ctx) }
        tasks.publish { |ctx| publish(ctx) }
        tasks.success(&@success) if @success
        tasks.failure(&@failure) if @failure
      end

      def verify_source!(release)
        @git.verify!(release, expected: @provider.fetch('SOURCE_COMMIT', @git.head))
      end

      def validate_release(ctx)
        verify_source!(ctx.release)
        publication_release(ctx.release)
        @validate&.call(ctx)
      end

      def prepare_release(ctx)
        run_stage(:prepare, ctx) { verify_source!(ctx.release) }
        verify_source!(ctx.release)
      end

      def prepare_publication(ctx)
        verify_source!(ctx.release)
        download_files(ctx)
        run_stage(:build, ctx) { @package.build!(ctx.release) }
        build_assets(ctx)
        check_containers(ctx)
        @git.preserve!(ctx.release, expected: @provider.fetch('SOURCE_COMMIT'))
      end

      def publish(ctx)
        release = publication_release(ctx.release)
        prepare_publication(ctx)
        check_attestation!(ctx)
        run_stage(:publish, ctx) { @publisher.publish!(release, package: @package) }
        verify_source!(release)
        run_stage(:host, ctx) { @host.publish!(release, package: @package, **host_options) } if @host
        publish_containers(ctx) if @host
        verify_registry(ctx)
      end

      def publication_release(release)
        return release unless @notes

        notes = @notes.read(release.version)
        raise ArgumentError, 'reviewed release notes must be a nonempty string' unless notes.is_a?(String) && !notes.strip.empty?

        Release.new(version: release.version, gemspec_version: release.gemspec_version, date: release.date, notes: notes)
      end
    end
  end
end
