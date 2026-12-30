# frozen_string_literal: true

require_relative '../package/ruby_gem'
require_relative '../publisher/ruby_gems'
require_relative '../source_control/git'
require_relative '../release'
require_relative '../version/ruby_constant'
require_relative '../version/channel'
require_relative 'state'
require_relative 'channel_build'
require_relative 'release_branch'
require_relative 'attestation'
require_relative '../execution_provider'

module RubyGemRelease
  module Workflow
    class Environment
      # The version preparation sets: the version input, or for a channel it names, the version capture computed.
      # A semantic release that keeps its commit off the branch finishes the version that capture found on its source commit without the input.
      def self.selected_version(provider)
        version = provider.fetch('INPUT_VERSION', '')
        return provider.fetch('RELEASE_FINISH_VERSION', '') if version.empty?

        Version::Channel.name?(version) ? provider.fetch('RELEASE_CHANNEL_VERSION', '') : version
      end

      # channels lists the declared prerelease channel names, or is nil when the workflow, named by unsupported, has none.
      # The sbom keyword is the SBOM that the workflow publishes, or nil when it has none.
      # branch_updates: and tag_updates: are the settings of the workflow. With branch_updates: :none, a release needs the version input unless
      # semantic: says commits choose the version. With tag_updates: :none, the version file keeps its own version.
      def initialize(provider: ExecutionProvider.current, source: nil, branches: nil, channels: nil, unsupported: 'this workflow', sbom: nil,
                     branch_updates: :push, tag_updates: :commit, semantic: false)
        @provider = provider
        @source = source
        @branch = ReleaseBranch.new(provider: provider, branches: branches)
        @channels = channels
        @unsupported = unsupported
        @sbom = sbom
        @branch_updates = branch_updates
        @tag_updates = tag_updates
        @semantic = semantic
      end

      def configure!
        names = %w[INPUT_VERSION INPUT_GEMSPEC_PATH DEFAULT_BRANCH GIT_USER_NAME GIT_USER_EMAIL RUBYGEMS_OWNER_ID]
        timezone = @provider.fetch('TZ', 'UTC')
        validate_timezone(timezone)
        attestations = Attestation.kinds(@provider.fetch('INPUT_ATTESTATIONS', ''))

        Version::Channel.current(@provider)

        @provider.export(names.to_h { |name| [name, @provider.fetch(name)] }.merge('TZ' => timezone, 'INPUT_ATTESTATIONS' => attestations.join(' ')))
      end

      def capture!(package: nil)
        channel = captured_channel
        check_inputs!(channel)
        check_branch
        validate_timezone(@provider.fetch('TZ', 'UTC'))
        git = configured_git
        git.check_clean!
        package ||= Package::RubyGem.new(gemspec: @provider.fetch('INPUT_GEMSPEC_PATH', @provider.fetch('GEMSPEC_PATH', '')) || '', directory: @provider.directory)
        release = initial_release(package)
        git.check_current!(allow_ancestor: true)
        @provider.export(captured_values(package, git, release, channel))
      end

      def resolve!(package: nil, publisher: Publisher::RubyGems.new, analysis: State.new(path: @provider.fetch('RELEASE_STATE_FILE', nil)).analysis)
        package ||= Package::RubyGem.new(gemspec: @provider.fetch('GEMSPEC_PATH', @provider.fetch('INPUT_GEMSPEC_PATH', '')) || '', directory: @provider.directory)
        authentication = authentication_for(publisher)
        version = prepared_version(package, analysis)
        check_prepared_files!
        @provider.export('RELEASE_VERSION' => version, 'RELEASE_AUTH_MODE' => authentication)
      end

      # The prerelease channel the version input names, checked against the declared channels, or nil.
      def channel
        requested_channel
      end

      private

      # A release that edits nothing has nothing to stage, and whatever changed is an error.
      def check_prepared_files!
        return @source.check_clean! if @source

        git = SourceControl::Git.new(directory: @provider.directory)
        source_commit? ? git.check_unchanged! : git.stage_changes!
      end

      def source_commit?
        @tag_updates == :none
      end

      # A workflow_run checks out the tip of the default branch for any other release, and CI may not have tested it.
      # An empty version can also be the missing output of an earlier job.
      def check_event!(channel)
        return if channel || !@provider.workflow_run?

        version = @provider.fetch('INPUT_VERSION', '')
        reason = version.empty? ? 'the version is empty' : "version #{version} is not one"
        raise ArgumentError, "Only a build of a declared prerelease channel can start from workflow_run, and #{reason}. " \
                             'For a channel build, pass the channel or the exact version of the build. Start any other release with workflow_dispatch.'
      end

      def check_inputs!(channel)
        check_event!(channel)
        check_commit_input!(channel)
        check_version_input! if channel.nil?
        check_attestations!
      end

      # The interface checks the commit itself before it runs any code of the project.
      def check_commit_input!(channel)
        return if channel || tag_only? || @provider.fetch('INPUT_COMMIT', '').empty?

        raise ArgumentError, 'the commit input needs a tag-only release or a channel build; any other release starts at the head of its branch'
      end

      def check_version_input!
        return unless tag_only? && !@semantic && @provider.fetch('INPUT_VERSION', '').empty?

        raise ArgumentError, 'a tag-only release needs an explicit version, because the branch does not keep the released version; give the version to release'
      end

      def tag_only?
        @branch_updates == :none
      end

      def check_attestations!
        kinds = Attestation.kinds(@provider.fetch('INPUT_ATTESTATIONS', ''))
        raise ArgumentError, 'attestations asks for sbom, but the release has no SBOM. Set sbom in rgr.json, or sbom: in the Rakefile.' if kinds.include?('sbom') && @sbom.nil?
      end

      def authentication_for(publisher)
        authentication = publisher.authentication
        raise ArgumentError, 'unsupported publisher authentication' unless [nil, 'rubygems'].include?(authentication)

        authentication.to_s
      end

      def requested_channel
        Version::Channel.requested(@provider, channels: @channels, unsupported: @unsupported)
      end

      # The requested channel. Tag names depend on it, and an exact version gives it only together with the exported value.
      def captured_channel
        channel = requested_channel
        version = exact_build(channel)
        @provider.export('RELEASE_CHANNEL_VERSION' => version) if version
        channel
      end

      # The version input when it is the exact version of a build of the channel, or nil.
      def exact_build(channel)
        version = @provider.fetch('INPUT_VERSION', '')
        version if channel && !Version::Channel.name?(version)
      end

      def channel_version(git, base, channel)
        channel ? ChannelBuild.new(git: git, name: channel, branch_updates: @branch_updates).version(base, exact: exact_build(channel)) : ''
      end

      def captured_values(package, git, release, channel)
        commit = git.head
        state = State.create!(directory: @provider.directory) if @provider.directory
        { 'TZ' => @provider.fetch('TZ', 'UTC'), 'GEMSPEC_PATH' => gemspec_path(package), 'GEMSPEC_VERSION' => release.version,
          'RELEASE_DATA_DIR' => @provider.directory.to_s,
          'RELEASE_DATE' => release.date.iso8601, 'SOURCE_COMMIT' => commit, 'RELEASE_STATE_FILE' => state.to_s,
          'SOURCE_DATE_EPOCH' => git.timestamp(commit), **commit_input, **computed_versions(git, commit, release.version, channel) }
      end

      # Later steps compare it with the commit of an existing release. An empty one replaces that of an earlier release in the same job.
      def commit_input
        { 'INPUT_COMMIT' => @provider.fetch('INPUT_COMMIT', '') }
      end

      def computed_versions(git, commit, base, channel)
        { 'RELEASE_CHANNEL_VERSION' => channel_version(git, base, channel) }.merge(channel ? {} : finished_release(git, commit, base))
      end

      # A release that keeps its commit off the branch is found by its tag, when a new run starts from the same source commit.
      # That run keeps the date of the release commit, because the changelog section has it.
      def finished_release(git, commit, base)
        return {} if @branch_updates == :push

        input = @provider.fetch('INPUT_VERSION', '')
        requested = [input, (base unless @semantic)].compact.find { |version| !version.empty? }
        release = git.release_from(commit, version: requested)
        date = release ? { 'RELEASE_DATE' => released_on(git, release).iso8601 } : {}
        @semantic ? date.merge('RELEASE_FINISH_VERSION' => finish_version(requested, release)) : date
      end

      # An explicit version is passed on by the input itself.
      def finish_version(requested, release)
        requested || release.nil? ? '' : release.version
      end

      def released_on(git, release)
        local_date(Time.at(Integer(git.timestamp(release.commit), 10)))
      end

      def gemspec_path(package)
        package.respond_to?(:gemspec) ? package.gemspec.to_s : ''
      end

      def prepared_version(package, analysis)
        version = source_commit? ? tagged_version(analysis) : package.version
        validate_version(version)
        analysis&.check!(head: @provider.fetch('SOURCE_COMMIT'), explicit_version: self.class.selected_version(@provider), version: version)
        selected = analysis ? analysis.version : self.class.selected_version(@provider)
        raise "Prepared version #{version} does not match selected version #{selected}" unless selected.empty? || version == selected

        version
      end

      # The version of a release that does not write it anywhere.
      def tagged_version(analysis)
        analysis ? analysis.version : self.class.selected_version(@provider)
      end

      def initial_release(package)
        version = package.version
        validate_version(version)
        input = @provider.fetch('INPUT_VERSION', '')
        validate_version(input) unless input.empty? || Version::Channel.name?(input)
        Release.new(version: version, gemspec_version: version, date: release_date)
      end

      def release_date
        local_date(Time.now)
      end

      def local_date(time)
        (@provider.fetch('TZ', nil) ? time.getlocal : time.getutc).to_date
      end

      def validate_timezone(timezone)
        valid = %r{\A[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*\z}.match?(timezone) &&
                File.file?(File.join('/usr/share/zoneinfo', timezone))
        raise ArgumentError, 'timezone must identify an installed timezone, such as UTC or America/New_York' unless valid
      end

      def configured_git
        (@source || SourceControl::Git.new(branch: @branch.name, directory: @provider.directory, branch_updates: @branch_updates, tag_updates: @tag_updates)).tap { |git| git.configure!(**@provider.git_identity) }
      end

      def check_branch
        return @source.check_branch!(ref: @provider.ref) if @source

        @branch.check!
      end

      def validate_version(version)
        return if Version::Components::WITH_PRERELEASE.match?(version)

        raise ArgumentError, 'Version must be MAJOR.MINOR.PATCH without leading zeros, or a RubyGems prerelease such as MAJOR.MINOR.PATCH.rc1'
      end
    end
  end
end
