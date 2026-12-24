# frozen_string_literal: true

require_relative '../package/ruby_gem'
require_relative '../publisher/ruby_gems'
require_relative '../source_control/git'
require_relative '../release'
require_relative '../version/ruby_constant'
require_relative '../version/channel'
require_relative 'state'
require_relative 'release_branch'
require_relative 'attestation'
require_relative '../execution_provider'

module RubyGemRelease
  module Workflow
    class Environment
      # The version preparation sets: the version input, or for a channel it names, the version capture computed.
      def self.selected_version(provider)
        version = provider.fetch('INPUT_VERSION', '')
        Version::Channel.name?(version) ? provider.fetch('RELEASE_CHANNEL_VERSION', '') : version
      end

      # channels lists the declared prerelease channel names, or is nil when the workflow, named by unsupported, has none.
      # The last keyword is the SBOM that the workflow publishes, or nil when it has none.
      def initialize(provider: ExecutionProvider.current, source: nil, branches: nil, channels: nil, unsupported: 'this workflow', sbom: nil)
        @provider = provider
        @source = source
        @branch = ReleaseBranch.new(provider: provider, branches: branches)
        @channels = channels
        @unsupported = unsupported
        @sbom = sbom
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
        channel = requested_channel
        check_branch
        check_attestations!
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
        git = @source || SourceControl::Git.new(directory: @provider.directory)
        @source ? git.check_clean! : git.stage_changes!
        @provider.export('RELEASE_VERSION' => version, 'RELEASE_AUTH_MODE' => authentication)
      end

      # The prerelease channel the version input names, checked against the declared channels, or nil.
      def channel
        requested_channel
      end

      private

      def check_attestations!
        kinds = Attestation.kinds(@provider.fetch('INPUT_ATTESTATIONS', ''))
        raise ArgumentError, 'attestations asks for sbom, but no sbom setting names the file. Set sbom in rgr.json, or sbom: in the Rakefile.' if kinds.include?('sbom') && @sbom.nil?
      end

      def authentication_for(publisher)
        authentication = publisher.authentication
        raise ArgumentError, 'unsupported publisher authentication' unless [nil, 'rubygems'].include?(authentication)

        authentication.to_s
      end

      def requested_channel
        Version::Channel.requested(@provider, channels: @channels, unsupported: @unsupported)
      end

      # Reuses the number of a tag made from this source commit, so a rerun completes the same prerelease.
      def channel_version(git, base, channel)
        return '' unless channel
        raise ArgumentError, "prerelease channels build on the next stable version, but the version is the prerelease #{base}; set a stable version such as #{base[/\A\d+\.\d+\.\d+/]}" if Version::Components.prerelease?(base)
        raise ArgumentError, "version #{base} is already released as v#{base}; a channel builds the next version, so start the next development iteration first" if git.tag_commit(base)

        source = git.head
        tags = git.tag_commits("v#{base}-#{channel}.*")
        number = Version::Channel.next_number(tags, base: base, name: channel) { |commit| commit == source || git.parents(commit).first == source }
        check_newer_build!(git, tags, base, channel, number, source)
        Version::Channel.gem_version(base, channel, number)
      end

      # A new number for a commit that an existing build already includes would rank a stale build above newer ones.
      def check_newer_build!(git, tags, base, channel, number, source)
        pattern = Version::Channel.tag_pattern(channel, base: base)
        numbered = tags.filter_map { |tag, commit| [Integer(pattern.match(tag)[2], 10), tag, commit] if pattern.match?(tag) }
        latest_number, latest_tag, latest = numbered.max
        return if latest.nil? || latest_number >= number
        raise ArgumentError, "build #{latest_tag} already includes source commit #{source}; start a new run from a newer commit" if git.contains?(git.parents(latest).first, source)
      end

      def captured_values(package, git, release, channel)
        commit = git.head
        state = State.create!(directory: @provider.directory) if @provider.directory
        { 'TZ' => @provider.fetch('TZ', 'UTC'), 'GEMSPEC_PATH' => gemspec_path(package), 'GEMSPEC_VERSION' => release.version,
          'RELEASE_DATA_DIR' => @provider.directory.to_s,
          'RELEASE_DATE' => release.date.iso8601, 'SOURCE_COMMIT' => commit, 'RELEASE_STATE_FILE' => state.to_s,
          'SOURCE_DATE_EPOCH' => git.timestamp(commit), 'RELEASE_CHANNEL_VERSION' => channel_version(git, release.version, channel) }
      end

      def gemspec_path(package)
        package.respond_to?(:gemspec) ? package.gemspec.to_s : ''
      end

      def prepared_version(package, analysis)
        version = package.version
        validate_version(version)
        analysis&.check!(head: @provider.fetch('SOURCE_COMMIT'), explicit_version: @provider.fetch('INPUT_VERSION', ''), version: version)
        selected = analysis ? analysis.version : self.class.selected_version(@provider)
        raise "Prepared version #{version} does not match selected version #{selected}" unless selected.empty? || version == selected

        version
      end

      def initial_release(package)
        version = package.version
        validate_version(version)
        input = @provider.fetch('INPUT_VERSION', '')
        validate_version(input) unless input.empty? || Version::Channel.name?(input)
        Release.new(version: version, gemspec_version: version, date: release_date)
      end

      def release_date
        (@provider.fetch('TZ', nil) ? Time.now.getlocal : Time.now.utc).to_date
      end

      def validate_timezone(timezone)
        valid = %r{\A[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*\z}.match?(timezone) &&
                File.file?(File.join('/usr/share/zoneinfo', timezone))
        raise ArgumentError, 'timezone must identify an installed timezone, such as UTC or America/New_York' unless valid
      end

      def configured_git
        (@source || SourceControl::Git.new(branch: @branch.name, directory: @provider.directory)).tap { |git| git.configure!(**@provider.git_identity) }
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
