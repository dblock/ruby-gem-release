# frozen_string_literal: true

require_relative 'lifecycle'
require_relative '../package/ruby_gem'
require_relative '../publisher/ruby_gems'
require_relative '../source_control/git'
require_relative '../release_host/github'
require_relative '../version/interface'
require_relative '../version/reference_set'
require_relative '../version/channel'
require_relative '../version/floating_tags'
require_relative '../channel'
require_relative '../changelog/github_release_notes'
require_relative 'release_branch'
require_relative 'tag_only'
require_relative 'source_commit'
require_relative 'pull_requests'

module RubyGemRelease
  module Workflow
    class RubyGem
      include Lifecycle
      include TagOnly
      include SourceCommit
      include PullRequests

      NEXT_VERSIONS = %i[major minor patch].freeze
      CHANNEL_NOTES_LIMIT = 250
      DEFAULT_HOST = Object.new.freeze
      private_constant :DEFAULT_HOST

      attr_reader :version, :changelog, :package, :publisher, :git, :host, :provider, :assets, :download

      # The kinds of floating tags, :major and :minor, that a stable release moves, or nil.
      attr_reader :floating_tags, :branches

      def initialize(version:, changelog:, provider: ExecutionProvider.current,
                     package: Package::RubyGem.new(gemspec: provider.fetch('GEMSPEC_PATH', provider.fetch('INPUT_GEMSPEC_PATH', '')) || '', directory: provider.directory),
                     publisher: Publisher::RubyGems.new,
                     git: nil, host: DEFAULT_HOST, branches: nil, assets: nil, download: nil,
                     validate: nil, success: nil, failure: nil, next_version: DEFAULT_NEXT_VERSION, version_references: nil, release_references: nil,
                     channels: {}, containers: nil, floating_tags: nil, destinations: Channel::DESTINATIONS, sbom: nil, branch_updates: :push, tag_updates: :commit)
        configure_version!(version, configure_branch_updates!(branch_updates, tag_updates, next_version), version_references, release_references)
        configure_channels!(channels)
        @changelog = changelog
        @package = package
        @publisher = publisher
        @provider = provider
        configure_branch!(branches, git, host)
        check_publishing!(floating_tags, destinations)
        configure_files!(assets, download, containers, sbom)
        configure_callbacks!(validate, success, failure)
      end

      def environment
        Environment.new(provider: @provider, branches: @branches, channels: @channels.keys, sbom: @sbom, **git_options)
      end

      # Where the run publishes: destinations:, or for a prerelease channel, what the channel lists.
      def publication
        channel.nil? ? @destinations : @channels.fetch(channel).destinations
      end

      def registry_publication?
        publication.include?(:rubygems)
      end

      # The allowed non-default branch this run releases from, or nil on the default branch.
      def release_branch
        @branch.name
      end

      private

      def configure_callbacks!(validate, success, failure)
        @validate = validate
        @success = success
        @failure = failure
      end

      def configure_channels!(channels)
        raise ArgumentError, 'channels must map channel names to RubyGemRelease::Channel objects' unless channels.is_a?(Hash) && channels.values.all?(Channel)

        @channels = channel_names(channels.keys).zip(channels.values).to_h.freeze
      end

      def configure_destinations!(destinations)
        @destinations = Channel.check_destinations!(destinations, name: 'destinations')
        raise ArgumentError, 'destinations: [:github] needs a host:, but host: is nil.' if @host.nil? && !@destinations.include?(:rubygems)
      end

      # Images follow the GitHub Release, so a release without one would silently leave them out.
      def configure_containers!(containers)
        super
        raise ArgumentError, 'containers require destinations: to include :github.' if containers && !@destinations.include?(:github)
      end

      # The SBOM is an asset of the GitHub Release.
      def configure_sbom!(sbom)
        super
        raise ArgumentError, 'sbom requires destinations: to include :github.' if sbom && !@destinations.include?(:github)
      end

      def check_channel_host!
        missing = @channels.select { |_, settings| settings.destination?(:github) }.keys
        raise ArgumentError, "channels #{missing.join(', ')} publish to :github, but host: is nil; use destinations: [:rubygems]" if @host.nil? && !missing.empty?

        kept = @channels.select { |_, settings| settings.keep }.keys
        raise ArgumentError, "channels #{kept.join(', ')} use keep:, but host does not implement prune_prereleases!" unless kept.empty? || @host.respond_to?(:prune_prereleases!)
      end

      def check_publishing!(floating_tags, destinations)
        configure_destinations!(destinations)
        check_channel_host!
        configure_floating_tags!(floating_tags)
      end

      def configure_floating_tags!(floating_tags)
        return if floating_tags.nil?

        @floating_tags = Version::FloatingTags.check!(floating_tags)
        raise ArgumentError, 'floating_tags require a git object that implements floating_tags!.' unless @git.respond_to?(:floating_tags!)
      end

      def channel_names(keys)
        names = keys.map { |name| Version::Channel.check!(name.to_s) }
        duplicates = names.tally.select { |_, count| count > 1 }.keys
        raise ArgumentError, "channels must have unique names: #{duplicates.join(', ')}" unless duplicates.empty?

        names
      end

      # The prerelease channel this run releases to, or nil for any other release.
      def channel
        Version::Channel.requested(@provider, channels: @channels.keys)
      end

      def host_publication?
        @host && publication.include?(:github)
      end

      def configure_branch!(branches, git, host)
        @branches = branches
        @branch = ReleaseBranch.new(provider: @provider, branches: branches)
        @git = git || SourceControl::Git.new(branch: release_branch, directory: @provider.directory, **git_options)
        check_git_updates!
        @host = host.equal?(DEFAULT_HOST) ? default_host : host
        pull_request
      end

      # A release from another branch must not replace the latest release of the default branch.
      def default_host
        return ReleaseHost::GitHub.new(latest: false) if release_branch

        @branch_updates == :push ? ReleaseHost::GitHub.new : ReleaseHost::GitHub.new(latest: :highest)
      end

      def configure_version!(version, next_version, version_references, release_references)
        configure_references!(version_references, release_references)
        @version = Version::Interface.check!(version)
        configure_next_version!(next_version)
      end

      # nil skips the next development version.
      def configure_next_version!(next_version)
        return if next_version.nil?

        part = next_version.to_sym if next_version.is_a?(String) || next_version.is_a?(Symbol)
        raise ArgumentError, 'next_version must be nil, :major, :minor, or :patch' unless NEXT_VERSIONS.include?(part)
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

      # A channel build previews the next stable version, so that version is the one compared.
      def check_newer_version!(version)
        check_released_commit!(version)
        return unless @git.respond_to?(:check_newer_version!)

        base = channel && Version::Channel.parse(version, channel)&.first
        base ? @git.check_newer_version!(base, build: version) : @git.check_newer_version!(version)
      end

      # A rerun may start from the parent of the tagged commit when it makes the same files, but not one that names its commit.
      def check_released_commit!(version)
        commit = @provider.fetch('INPUT_COMMIT', '')
        return if commit.empty? || channel || !@git.respond_to?(:released_from) || @git.tag_commit(version).nil?

        tag = Version::Channel.tag(version)
        source = @git.released_from(tag)
        return if source == commit

        raise ArgumentError, "#{tag} is already released from #{source}, which is not the commit input; give that commit to finish the release, or release a higher version"
      end

      # These checks come before any edit.
      def check_releasable!(version)
        check_last_pull_request!(version)
        check_newer_version!(version)
        dated_changelog && TagOnly.check_dated!(dated_changelog, version)
      end

      # A failure before the release commit puts back the edited files.
      def stage_release!(&)
        @git.respond_to?(:stage_release!) ? @git.stage_release!(&) : @git.stage_changes!(&)
      end

      def validate_release(ctx)
        check_newer_version!(ctx.release.version)
        return @validate.call(ctx) if @validate

        return if @changelog.nil? || generated_notes? || @changelog.released?(ctx.release.version) || @changelog.pending?

        raise ArgumentError, 'Nothing to release: no pending changelog notes'
      end

      # A changelog that implements generate_notes supplies release notes instead of editing a file.
      def notes_generator?
        @changelog.respond_to?(:generate_notes)
      end

      # A prerelease channel run never edits the changelog, so it generates its notes, unless the changelog is off.
      def generated_notes?
        notes_generator? || (!channel.nil? && !@changelog.nil?)
      end

      def prepare_release(ctx)
        check_releasable!(ctx.release.version)
        ctx = record_generated_notes(ctx)
        stage_release! do
          run_stage(:prepare, ctx) do
            channel ? prepare_channel_files(ctx.release) : prepare_stable_files(ctx.release)
          end
          @git.check_unchanged! if source_commit?
        end
      end

      def prepare_stable_files(release)
        @version.check_workflow_files! if @next_version && @version.respond_to?(:check_workflow_files!)
        prepare_release_files(release)
        update_release_references(prepared_version(release)) if @release_references
      end

      # The build-only version change of a channel release: the version and version references, never the changelog.
      def prepare_channel_files(release)
        set_version!(release)
        @version_references&.update!(release.version, tag_only: tag_only?)
      end

      # Release references point at the latest release, so a prerelease updates only version references.
      def update_release_references(version)
        (Version::Components.prerelease?(version) ? @version_references : @release_references)&.update!(version, tag_only: tag_only?)
      end

      def prepare_release_files(release)
        set_version!(release) unless Environment.selected_version(@provider).empty?
        @changelog&.release!(release.with_version(prepared_version(release)))
      end

      def prepare_publication(ctx)
        commit_release(ctx)
        download_files(ctx)
        run_stage(:build, ctx) do
          check_release_commit!(ctx)
          @package.build!(ctx.release)
        end
        build_assets(ctx)
        check_containers(ctx)
        run_stage(:tag, ctx) { generated_notes? ? @git.tag!(ctx.release, notes: ctx.release_notes) : @git.tag!(ctx.release) }
        check_release_commit!(ctx)
      end

      def commit_release(ctx)
        @git.check_source!(ctx.release) if @git.respond_to?(:check_source!)
        check_newer_version!(ctx.release.version)
        run_stage(:commit, ctx) { @git.commit!(ctx.release) }
      end

      # Generates notes once, before any edits; later steps reuse the recorded text, and a rerun after the
      # tag was pushed reads them from the tag's message instead of generating them again.
      def record_generated_notes(ctx)
        check_recorded_notes!(ctx)
        return ctx if ctx.release_notes || !generated_notes?

        notes = tagged_notes(ctx.release.version) || generate_notes(ctx.release, source_commit: @provider.fetch('SOURCE_COMMIT'))
        ctx.record_release_notes!(SourceControl::Git.normalized_notes(notes))
        ctx.refresh
      end

      def tagged_notes(version)
        return unless @git.respond_to?(:release_notes) && @git.tag_commit(version)

        @git.release_notes(version) || raise(ArgumentError, "Release tag #{Version::Channel.tag(version)} has no generated release notes in its message")
      end

      # A channel run uses a changelog that generates notes, or else lists the commits since the last stable release tag.
      def generate_notes(release, source_commit:)
        return @changelog.generate_notes(release, source_commit: source_commit) if notes_generator?

        previous = Changelog::GitHubReleaseNotes::PreviousRelease.new.tag(head: source_commit, below: release.version)
        subjects = SourceControl::Git.command('log', '--first-parent', '--format=%s', "--max-count=#{CHANNEL_NOTES_LIMIT + 1}",
                                              previous ? "#{previous}..#{source_commit}" : source_commit).lines(chomp: true)
        lines = subjects.first(CHANNEL_NOTES_LIMIT).map { |subject| "- #{subject}" }
        lines << '- And earlier commits.' if subjects.size > CHANNEL_NOTES_LIMIT
        "#{previous ? "Changes since #{previous}:" : 'Changes:'}\n\n#{lines.join("\n")}"
      end

      def check_recorded_notes!(ctx)
        raise ArgumentError, 'recorded release notes require a changelog that generates them' if ctx.release_notes && !generated_notes?
      end

      # Publication never generates notes, so a state without them fails before anything is published.
      def check_generated_notes!(ctx)
        check_recorded_notes!(ctx)
        raise ArgumentError, 'release state has no generated release notes; rerun preparation' if generated_notes? && ctx.release_notes.nil?
      end

      def publish(ctx)
        check_generated_notes!(ctx)
        hosted = hosted_release(ctx.release) if @host
        prepare_publication(ctx)
        check_attestation!(ctx)
        push_and_publish(ctx)
        publish_hosted(hosted, ctx) if host_publication?
        move_floating_tags(ctx)
        verify_registry(ctx) if registry_publication?
        prune_channel(ctx)
      end

      # A channel tag reserves the build number, so it is pushed before any destination gets the build.
      def push_and_publish(ctx)
        push_release(ctx) if channel
        publish_registry(ctx)
        push_release(ctx) unless channel
      end

      def publish_hosted(hosted, ctx)
        run_stage(:host, ctx) { @host.publish!(hosted, package: @package, **host_options) }
        publish_containers(ctx)
      end

      # Moves floating tags only after the hosted release, and never for a prerelease.
      def move_floating_tags(ctx)
        return unless @floating_tags

        version = ctx.release.version
        return puts("Floating tags are not moved for the #{version} prerelease.") if channel || Version::Components.prerelease?(version)

        run_stage(:floating_tags, ctx) do
          moved = @git.floating_tags!(version, @floating_tags)
          puts(moved.empty? ? "No floating tags moved to v#{version}." : "Floating tags at v#{version}: #{moved.join(', ')}.")
        end
      end

      # Removes the channel's old GitHub prereleases after this one is published; RubyGems versions stay.
      def prune_channel(ctx)
        keep = channel && @channels.fetch(channel).keep
        return unless keep

        removed = prune_prereleases(Version::Channel.tag(ctx.release.version), keep)
        puts(removed.empty? ? "Removed no old #{channel} prereleases." : "Removed old #{channel} prereleases: #{removed.join(', ')}.")
      end

      def prune_prereleases(tag, keep)
        @host.prune_prereleases!(channel: channel, keep: keep, current: tag)
      rescue StandardError => e
        raise "#{tag} is published, but removing old #{channel} prereleases failed; rerun to finish. #{e.message}"
      end

      def push_release(ctx)
        run_stage(:push, ctx) { @git.push!(ctx.release) }
      end

      def publish_registry(ctx)
        return unless registry_publication?

        run_stage(:publish, ctx) do
          check_release_commit!(ctx)
          @publisher.publish!(ctx.release, package: @package)
        end
      end

      # The hooks and commands of the release must leave its commit checked out.
      def check_release_commit!(ctx)
        @git.check_release_commit!(ctx.release) if @git.respond_to?(:check_release_commit!)
      end

      # Reads changelog notes before any publication, so a missing section fails before the gem is pushed.
      def hosted_release(release)
        return release if release.notes
        return release.with_notes("Release #{release.version}.") if @changelog.nil?
        return release unless @changelog.respond_to?(:notes)

        release.with_notes(@changelog.notes(release.version))
      end

      # A channel release commits nothing back, so there is no next development iteration.
      def prepare_next(ctx)
        return puts("The #{channel} prerelease commits nothing back, so there is no next development iteration.") if channel
        return puts('The release pushes only its tag, so there is no next development iteration.') if tag_only?

        pull_request? ? propose_release(ctx) : push_next(ctx)
      end

      def push_next(ctx)
        return puts('The next development version is disabled.') unless @next_version

        next_ctx = stage_next!(ctx)
        run_stage(:commit_next, next_ctx) { @git.commit_next!(next_ctx.release) }
        run_stage(:push_next, next_ctx) { @git.push! }
        ctx.record_next_version!(next_ctx.release.next_version)
      end

      def stage_next!(ctx)
        next_ctx = ctx
        @git.stage_changes! do
          run_stage(:next, ctx, after_context: -> { next_ctx }) do
            next_ctx = ctx.with(release: ctx.release.with_next_version(@version.increment!(from: ctx.release.version, **increment_options)))
            @version_references&.update!(next_ctx.release.next_version)
            @changelog&.next!(next_ctx.release)
          end
        end
        next_ctx
      end
    end
  end
end
