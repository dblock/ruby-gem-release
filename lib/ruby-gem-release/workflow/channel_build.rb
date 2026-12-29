# frozen_string_literal: true

require_relative '../version/channel'
require_relative '../version/components'

module RubyGemRelease
  module Workflow
    # Selects the version of a prerelease channel build. A commit that already has a build keeps it. A new build
    # previews the version file, or without branch updates, a version that follows the releases of the branch.
    class ChannelBuild
      include Version::Components

      ADVICE = {
        push: 'start the next development iteration first',
        pull_request: 'merge the pull request of that release first',
        none: 'raise the version in the version file, because another branch released this one'
      }.freeze
      private_constant :ADVICE

      def initialize(git:, name:, branch_updates:)
        @git = git
        @name = name
        @branch_updates = branch_updates
      end

      # The gem version of the build, such as `0.2.0.pre.next.14`.
      def version(file_version)
        source = @git.head
        existing(source) || new_build(file_version, source)
      end

      private

      # The highest build of a source commit, whatever was released since.
      def existing(source)
        builds = @git.tags_from(source, "v*-#{@name}.*").filter_map { |tag| Version::Channel.tag_pattern(@name).match(tag)&.captures }
        base, number = builds.max_by { |version, build| [Gem::Version.new(version), Integer(build, 10)] }
        Version::Channel.gem_version(base, @name, number) if base
      end

      def new_build(file_version, source)
        base = base(file_version)
        check_includes_release!(source)
        check_newer_commit!(source)
        number = Version::Channel.next_number(@git.tag_commits("v#{base}-#{@name}.*"), base: base, name: @name)
        Version::Channel.gem_version(base, @name, number)
      end

      def base(file_version)
        version = @branch_updates == :none ? after_releases(file_version) : file_version
        raise ArgumentError, "prerelease channels build on the next stable version, but the version is the prerelease #{version}; set a stable version such as #{version[/\A\d+\.\d+\.\d+/]}" if Version::Components.prerelease?(version)
        raise ArgumentError, "version #{version} is already released as v#{version}; a channel builds the next version, so #{ADVICE.fetch(@branch_updates)}" if @git.tag_commit(version)

        version
      end

      # The version file, unless a stable release of the branch has caught up with it.
      def after_releases(file_version)
        return file_version if released.nil? || Gem::Version.new(file_version) > released.number

        next_version(from: released.version)
      end

      # The highest stable release of the branch.
      def released
        return @released if defined?(@released)

        @released = @git.highest_stable_release
      end

      # A build ranks above that release, so it must have everything that was released. A commit of a side branch can be on
      # the branch without it.
      def check_includes_release!(source)
        return if released.nil? || @git.contains?(source, release_source)

        raise ArgumentError, "source commit #{source} does not include #{release_source}, which #{released.tag} was released from; start a new run from a newer commit"
      end

      # Without branch updates, a source commit can have the title of a release commit, but not its trailer.
      def release_source
        @branch_updates == :none ? @git.released_from(released.tag) : released.source
      end

      # A new number for a commit that a build already includes would rank a stale build above newer ones.
      def check_newer_commit!(source)
        builds = @git.tags_with(source, "v*-#{@name}.*").grep(Version::Channel.tag_pattern(@name))
        newer = builds.find { |tag| @git.released_from(tag) != source }
        raise ArgumentError, "#{newer} already includes source commit #{source}; start a new run from a newer commit" if newer
      end
    end
  end
end
