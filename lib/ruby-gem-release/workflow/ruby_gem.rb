# frozen_string_literal: true

require_relative 'lifecycle'
require_relative '../package/ruby_gem'
require_relative '../destination/ruby_gems'
require_relative '../source_control/git'
require_relative '../hosting/github_release'
require_relative '../version/interface'
require_relative '../version/reference_set'
require_relative 'release_branch'

module RubyGemRelease
  module Workflow
    class RubyGem
      include Lifecycle

      NEXT_VERSIONS = %i[major minor patch].freeze
      DEFAULT_HOSTING = Object.new.freeze
      private_constant :DEFAULT_HOSTING

      attr_reader :version, :changelog, :package, :destination, :git, :hosting, :provider, :assets, :download

      def initialize(version:, changelog:, provider: ExecutionProvider.current,
                     package: Package::RubyGem.new(gemspec: provider.fetch('GEMSPEC_PATH', provider.fetch('INPUT_GEMSPEC_PATH', '')) || '', directory: provider.directory),
                     destination: Destination::RubyGems.new,
                     git: nil, hosting: DEFAULT_HOSTING, branches: nil, assets: nil, download: nil,
                     validate: nil, success: nil, failure: nil, next_version: :patch, version_references: nil, release_references: nil)
        configure_version!(version, next_version, version_references, release_references)
        @changelog = changelog
        @package = package
        @destination = destination
        @provider = provider
        configure_branch!(branches, git, hosting)
        configure_files!(assets, download)
        @validate = validate
        @success = success
        @failure = failure
      end

      def environment
        Environment.new(provider: @provider, branches: @branches)
      end

      # The allowed non-default branch this run releases from, or nil on the default branch.
      def release_branch
        @branch.name
      end

      private

      def configure_branch!(branches, git, hosting)
        @branches = branches
        @branch = ReleaseBranch.new(provider: @provider, branches: branches)
        @git = git || SourceControl::Git.new(branch: release_branch, directory: @provider.directory)
        @hosting = hosting.equal?(DEFAULT_HOSTING) ? default_hosting : hosting
      end

      # A release from another branch must not replace the latest release of the default branch.
      def default_hosting
        release_branch ? Hosting::GitHubRelease.new(latest: false) : Hosting::GitHubRelease.new
      end

      def configure_version!(version, next_version, version_references, release_references)
        configure_references!(version_references, release_references)
        @version = Version::Interface.check!(version)
        part = next_version.to_sym if next_version.is_a?(String) || next_version.is_a?(Symbol)
        raise ArgumentError, 'next_version must be :major, :minor, or :patch' unless NEXT_VERSIONS.include?(part)
        raise ArgumentError, "version object's increment! must accept part: to use next_version: #{part.inspect}" unless part == :patch || increment_accepts_part?

        @next_version = part
      end

      # Version references follow the release and next versions; release references follow only the release.
      def configure_references!(version_references, release_references)
        @version_references = Version::ReferenceSet.new(version_references, name: 'version_references') if version_references
        release = Version::ReferenceSet.new(release_references, name: 'release_references') if release_references
        @release_references = [@version_references, release].compact.reduce(:+)
      end

      def increment_accepts_part?
        @version.method(:increment!).parameters.any? { |type, name| %i[keyrest rest].include?(type) || (%i[key keyreq].include?(type) && name == :part) }
      end

      def increment_options
        @next_version == :patch ? {} : { part: @next_version }
      end

      def install_callbacks(tasks)
        tasks.validate { |ctx| validate_with_hooks(ctx) }
        tasks.prepare { |ctx| prepare_release(ctx) }
        tasks.publish { |ctx| publish(ctx) }
        tasks.bump { |ctx| prepare_next(ctx) }
        tasks.success(&@success) if @success
        tasks.failure(&@failure) if @failure
      end

      def validate_release(ctx)
        return @validate.call(ctx) if @validate

        return if @changelog.nil? || notes_generator? || @changelog.released?(ctx.release.version) || @changelog.pending?

        raise ArgumentError, 'Nothing to release: no pending changelog notes'
      end

      # A changelog that implements generate_notes supplies release notes instead of editing a file.
      def notes_generator?
        @changelog.respond_to?(:generate_notes)
      end

      def prepare_release(ctx)
        ctx = record_generated_notes(ctx)
        @git.stage_changes! do
          run_stage(:prepare_release, ctx) do
            prepare_release_files(ctx.release)
            update_release_references(@version.read) if @release_references
          end
        end
      end

      # Release references point at the latest release, so a prerelease updates only version references.
      def update_release_references(version)
        (Version::Components.prerelease?(version) ? @version_references : @release_references)&.update!(version)
      end

      def prepare_release_files(release)
        @version.set!(release.version) unless @provider.fetch('INPUT_VERSION', '').empty?
        @changelog&.release!(release.with_version(@version.read))
      end

      def prepare_publication(ctx)
        run_stage(:commit_release, ctx) { @git.commit!(ctx.release) }
        download_files(ctx)
        run_stage(:build_package, ctx) { @package.build!(ctx.release) }
        build_assets(ctx)
        run_stage(:tag_release, ctx) { notes_generator? ? @git.tag!(ctx.release, notes: ctx.release_notes) : @git.tag!(ctx.release) }
      end

      # Generates notes once, before any edits; later steps reuse the recorded text, and a rerun after the
      # tag was pushed reads them from the tag's message instead of generating them again.
      def record_generated_notes(ctx)
        check_recorded_notes!(ctx)
        return ctx if ctx.release_notes || !notes_generator?

        notes = tagged_notes(ctx.release.version) || @changelog.generate_notes(ctx.release, source_commit: @provider.fetch('SOURCE_COMMIT'))
        ctx.record_release_notes!(SourceControl::Git.normalized_notes(notes))
        ctx.refresh
      end

      def tagged_notes(version)
        return unless @git.respond_to?(:release_notes) && @git.tag_commit(version)

        @git.release_notes(version) || raise(ArgumentError, "Release tag v#{version} has no generated release notes in its message")
      end

      def check_recorded_notes!(ctx)
        raise ArgumentError, 'recorded release notes require a changelog that generates them' if ctx.release_notes && !notes_generator?
      end

      # Publication never generates notes, so a state without them fails before anything is published.
      def check_generated_notes!(ctx)
        check_recorded_notes!(ctx)
        raise ArgumentError, 'release state has no generated release notes; rerun preparation' if notes_generator? && ctx.release_notes.nil?
      end

      def publish(ctx)
        check_generated_notes!(ctx)
        hosted = hosted_release(ctx.release) if @hosting
        prepare_publication(ctx)
        check_attestation!(ctx)
        run_stage(:publish_registry, ctx) { @destination.publish!(ctx.release, package: @package) }
        run_stage(:push_release, ctx) { @git.push!(ctx.release) }
        run_stage(:publish_hosted_release, ctx) { @hosting.publish!(hosted, package: @package, **hosting_options) } if @hosting
        verify_registry(ctx)
      end

      # Reads changelog notes before any publication, so a missing section fails before the gem is pushed.
      def hosted_release(release)
        return release if release.notes || !@changelog.respond_to?(:notes)

        release.with_notes(@changelog.notes(release.version))
      end

      def prepare_next(ctx)
        next_ctx = stage_next!(ctx)
        run_stage(:commit_next, next_ctx) { @git.commit_next!(next_ctx.release) }
        run_stage(:push_next, next_ctx) { @git.push! }
        ctx.record_next_version!(next_ctx.release.next_version)
      end

      def stage_next!(ctx)
        next_ctx = ctx
        @git.stage_changes! do
          run_stage(:prepare_next, ctx, after_context: -> { next_ctx }) do
            next_ctx = ctx.with(release: ctx.release.with_next_version(@version.increment!(from: ctx.release.version, **increment_options)))
            @version_references&.update!(next_ctx.release.next_version)
            @changelog&.prepare_next!(next_ctx.release)
          end
        end
        next_ctx
      end
    end
  end
end
