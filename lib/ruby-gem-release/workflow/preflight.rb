# frozen_string_literal: true

require_relative '../channel'
require_relative '../execution_provider'
require_relative '../execution_provider/github'
require_relative 'ruby_gems_credentials'
require_relative 'github_permissions'
require_relative 'environment'
require_relative 'tag_only'
require_relative '../version/channel'
require_relative '../version/floating_tags'

module RubyGemRelease
  module Workflow
    # Checks release prerequisites without editing files, pushing, or publishing.
    class Preflight
      # The tag that a tag-only release checks when no version is known yet, as in a semantic release.
      UNKNOWN_TAG = 'v0.0.0-preflight'
      UNKNOWN_VERSION = '0.0.0'

      # tag_only: is a release that pushes only its tag, and dated_changelog: the changelog that must already have its section.
      # destinations: lists where the run publishes, `:github` and `:rubygems`; without `:rubygems`, Trusted Publishing is not checked.
      def initialize(publisher:, provider: ExecutionProvider.current, output: $stdout, github: nil, branch: nil, destinations: Channel::DESTINATIONS, containers: nil, floating_tags: nil,
                     tag_only: false, dated_changelog: nil)
        @branch = branch
        @registry = registry?(destinations)
        @publisher = publisher
        @provider = provider
        @output = output
        @github = github
        @containers = containers
        @floating_tags = floating_tags
        @tag_only = tag_only
        @dated_changelog = dated_changelog
      end

      def check!
        check_tag_only if @tag_only && !channel
        @output.puts(trusted_publishing)
        @output.puts(github_permissions)
        @output.puts(@containers.preflight(release_version, provider: @provider)) if @containers
      end

      private

      def registry?(destinations)
        raise ArgumentError, 'destinations must be a list of :github and :rubygems' unless destinations.is_a?(Array) && (destinations - Channel::DESTINATIONS).empty?

        destinations.include?(:rubygems)
      end

      def check_tag_only
        @output.puts('Skipped branch push checks: a tag-only release pushes only its tag')
        return unless @dated_changelog

        TagOnly.check_dated!(@dated_changelog, selected_version)
        @output.puts("Verified the dated changelog section for #{selected_version}")
      end

      def github_permissions
        return 'Skipped GitHub permissions: not running on GitHub Actions' unless @github || @provider.is_a?(ExecutionProvider::GitHub)

        (@github || GitHubPermissions.new(branch: @branch || @provider.fetch('DEFAULT_BRANCH', ''), tag: release_tag, push: channel || @tag_only ? :tag : :branch,
                                          floating_tags: floating_tag_names,
                                          api: GitHubAPI.new(repository: @provider.fetch('GITHUB_REPOSITORY', nil)))).check!
      end

      def release_tag
        version = release_version
        return UNKNOWN_TAG if version.nil? && @tag_only

        Version::Channel.tag(version, name: channel) if version
      end

      def floating_tag_names
        version = release_version || (UNKNOWN_VERSION if @tag_only)
        return [] unless @floating_tags && version && !channel && Version::Components::WITH_PRERELEASE.match?(version)

        Version::FloatingTags.names(version, @floating_tags)
      end

      def release_version
        checked_out = @tag_only && !channel ? '' : @provider.fetch('GEMSPEC_VERSION', '')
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
