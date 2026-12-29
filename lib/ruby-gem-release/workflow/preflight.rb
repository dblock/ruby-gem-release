# frozen_string_literal: true

require_relative '../channel'
require_relative '../execution_provider'
require_relative '../execution_provider/github'
require_relative 'ruby_gems_credentials'
require_relative 'github_permissions'
require_relative 'pull_request_permissions'
require_relative 'environment'
require_relative 'tag_only'
require_relative '../version/channel'
require_relative '../version/floating_tags'

module RubyGemRelease
  module Workflow
    # Checks release prerequisites without editing files, pushing, or publishing.
    class Preflight
      # The tag that a release checks when no version is known yet, as in a semantic release.
      UNKNOWN_TAG = 'v0.0.0-preflight'
      UNKNOWN_VERSION = '0.0.0'

      # tag_only: is a release that pushes only its tag, and dated_changelog: the changelog that must already have its section.
      # pull_request: checks the pull request of a release that brings its commits to the branch with one.
      # advise: says that the workflow has a branch_updates: setting to recommend.
      # semantic: says that commits choose its version, so the checked-out version is not the one it releases.
      # github_access: is what the release does on GitHub: :push, or only create the GitHub Release with :release, or :none of them.
      # destinations: lists where the run publishes, `:github` and `:rubygems`; without `:rubygems`, Trusted Publishing is not checked.
      def initialize(publisher:, provider: ExecutionProvider.current, output: $stdout, github: nil, branch: nil, destinations: Channel::DESTINATIONS, containers: nil, floating_tags: nil,
                     tag_only: false, dated_changelog: nil, pull_request: nil, semantic: false, advise: false, github_access: :push)
        @branch = branch
        @registry = registry?(destinations)
        @publisher = publisher
        @provider = provider
        @output = output
        @github = github
        @containers = containers
        @advise = advise
        @floating_tags = floating_tags
        configure_updates!(tag_only, dated_changelog, pull_request, semantic, github_access)
      end

      def check!
        check_branch_updates
        @output.puts(trusted_publishing)
        @output.puts(github_permissions)
        @output.puts(@containers.preflight(release_version, provider: @provider)) if @containers
      end

      private

      def registry?(destinations)
        raise ArgumentError, 'destinations must be a list of :github and :rubygems' unless destinations.is_a?(Array) && (destinations - Channel::DESTINATIONS).empty?

        destinations.include?(:rubygems)
      end

      def configure_updates!(tag_only, dated_changelog, pull_request, semantic, github_access)
        @github_access = github_access
        @tag_only = tag_only
        @dated_changelog = dated_changelog
        @pull_request = pull_request
        @semantic = semantic
      end

      def check_branch_updates
        check_tag_only if @tag_only && !channel
        @output.puts(@pull_request.preflight(release_version, channel: channel)) if @pull_request
      end

      def check_tag_only
        @output.puts('Skipped branch push checks: a tag-only release pushes only its tag')
        return unless @dated_changelog

        TagOnly.check_dated!(@dated_changelog, selected_version)
        @output.puts("Verified the dated changelog section for #{selected_version}")
      end

      def github?
        @provider.is_a?(ExecutionProvider::GitHub)
      end

      def github_permissions
        return 'Skipped GitHub permissions: not running on GitHub Actions' unless @github || github?

        return github_release_access unless @github_access == :push

        github = @github || GitHubPermissions.new(branch: @branch || @provider.fetch('DEFAULT_BRANCH', ''), tag: release_tag, push: pushes_only_tag? ? :tag : :branch,
                                                  floating_tags: floating_tag_names, api: api, advise: @advise)
        [*github.check!, *pull_request_permissions]
      end

      # A release that pushes nothing needs no branch and tag rules checked.
      def github_release_access
        return 'Skipped GitHub permissions: this release pushes nothing and creates no GitHub Release' if @github_access == :none

        GitHubPermissions.check_release!(tag: UNKNOWN_TAG)
      end

      def pull_request_permissions
        return [] if @pull_request.nil? || channel

        PullRequestPermissions.new(branch: "#{SourceControl::Git::PullRequest::RELEASE_BRANCHES}/#{release_tag}", api: api, finishing: @pull_request.finishing?(release_version)).check!
      end

      def api
        GitHubAPI.new(repository: @provider.fetch('GITHUB_REPOSITORY', nil))
      end

      def pushes_only_tag?
        channel || @tag_only || @pull_request
      end

      # Whether the checked-out version is not the one that the release has.
      def unversioned?
        channel.nil? && (@tag_only || (@semantic && !@pull_request.nil?))
      end

      def release_tag
        version = release_version
        return UNKNOWN_TAG if version.nil? && unversioned?

        Version::Channel.tag(version, name: channel) if version
      end

      def floating_tag_names
        version = release_version || (UNKNOWN_VERSION if unversioned?)
        return [] unless @floating_tags && version && !channel && Version::Components::WITH_PRERELEASE.match?(version)

        Version::FloatingTags.names(version, @floating_tags)
      end

      def release_version
        checked_out = unversioned? ? '' : @provider.fetch('GEMSPEC_VERSION', '')
        [selected_version, checked_out].find { |value| !value.empty? }
      end

      def selected_version
        Environment.selected_version(@provider)
      end

      def channel
        Version::Channel.current(@provider)
      end

      def trusted_publishing
        return 'Skipped RubyGems Trusted Publishing: the publisher does not use RubyGems authentication' unless @publisher.authentication == 'rubygems'
        return "Skipped RubyGems Trusted Publishing: #{channel ? "the #{channel} prerelease" : 'this release'} is published only to GitHub" unless @registry

        summary = RubyGemsCredentials.new(owner: @provider.fetch('RUBYGEMS_OWNER_ID', ''), provider: @provider).check!
        details = summary.except('scopes').map { |name, value| "#{name} #{value}" }
        "Verified RubyGems Trusted Publishing: #{[*details, "scopes #{summary.fetch('scopes').join(', ')}"].join('; ')}"
      end
    end
  end
end
