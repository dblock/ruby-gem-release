# frozen_string_literal: true

require_relative '../channel'
require_relative '../execution_provider'
require_relative '../execution_provider/github'
require_relative 'ruby_gems_credentials'
require_relative 'github_permissions'
require_relative 'environment'
require_relative '../version/channel'
require_relative '../version/floating_tags'

module RubyGemRelease
  module Workflow
    # Checks release prerequisites without editing files, pushing, or publishing.
    class Preflight
      # publish: lists where the run publishes, `:github` and `:rubygems`; without `:rubygems`, Trusted Publishing is not checked.
      def initialize(destination:, provider: ExecutionProvider.current, output: $stdout, github: nil, branch: nil, publish: Channel::PUBLISH, containers: nil, floating_tags: nil)
        @branch = branch
        targets = publish.map { |value| Channel.target(value) } if publish.is_a?(Array)
        raise ArgumentError, 'publish must be a list of :github and :rubygems' unless targets && (targets - Channel::PUBLISH).empty?

        @registry = targets.include?(:rubygems)
        @destination = destination
        @provider = provider
        @output = output
        @github = github
        @containers = containers
        @floating_tags = floating_tags
      end

      def check!
        @output.puts(trusted_publishing)
        @output.puts(github_permissions)
        @output.puts(@containers.preflight(release_version, provider: @provider)) if @containers
      end

      private

      def github_permissions
        return 'Skipped GitHub permissions: not running on GitHub Actions' unless @github || @provider.is_a?(ExecutionProvider::GitHub)

        (@github || GitHubPermissions.new(branch: @branch || @provider.fetch('DEFAULT_BRANCH', ''), tag: release_tag, push: channel ? :tag : :branch,
                                          floating_tags: floating_tag_names,
                                          api: GitHubAPI.new(repository: @provider.fetch('GITHUB_REPOSITORY', nil)))).check!
      end

      def release_tag
        version = release_version
        Version::Channel.tag(version, name: channel) if version
      end

      def floating_tag_names
        version = release_version
        return [] unless @floating_tags && version && !channel && Version::Components::WITH_PRERELEASE.match?(version)

        Version::FloatingTags.names(version, @floating_tags)
      end

      def release_version
        [Environment.selected_version(@provider), @provider.fetch('GEMSPEC_VERSION', '')].find { |value| !value.empty? }
      end

      def channel
        Version::Channel.current(@provider)
      end

      def trusted_publishing
        return 'Skipped RubyGems Trusted Publishing: the destination does not use RubyGems authentication' unless @destination.authentication == 'rubygems'
        return "Skipped RubyGems Trusted Publishing: #{channel ? "the #{channel} prerelease" : 'this release'} is published only to GitHub" unless @registry

        summary = RubyGemsCredentials.new(owner: @provider.fetch('RUBYGEMS_OWNER_ID', ''), provider: @provider).check!
        details = summary.except('scopes').map { |name, value| "#{name} #{value}" }
        "Verified RubyGems Trusted Publishing: #{[*details, "scopes #{summary.fetch('scopes').join(', ')}"].join('; ')}"
      end
    end
  end
end
