# frozen_string_literal: true

require_relative 'github_permissions'

module RubyGemRelease
  module Workflow
    # Checks that the job's GitHub token can push the branch of the release pull request and open it, without changing anything.
    class PullRequestPermissions
      include Rulesets

      BLOCKERS = %w[creation required_signatures required_status_checks required_deployments].freeze
      TAG_ONLY_ADVICE = 'A release with branch-updates set to none pushes only its tag, and needs no release branch and no pull request.'
      SETTING = 'allow it in the Actions settings of the repository'

      # branch: is the branch that the pull request comes from, such as release/v1.2.0.
      # finishing: says that its version is already tagged, so an earlier run may have pushed the branch.
      def initialize(branch:, api: GitHubAPI.new, remote: 'origin', finishing: false)
        @branch = branch
        @finishing = finishing
        @api = api
        @remote = remote
      end

      def check!
        [*check_branch!, creation]
      end

      private

      def check_branch!
        parent = SourceControl::Git::PullRequest::RELEASE_BRANCHES
        raise "The branch #{parent} leaves no room for the branch #{@branch} of the release pull request; rename or delete it." if remote_branch?(parent)
        return existing_branch if remote_branch?(@branch)

        check_push!
        failures = blocked_rules
        raise "GitHub rules would reject the branch of the release pull request: #{failures.join('; ')}. #{TAG_ONLY_ADVICE}" unless failures.empty?

        ["Verified GitHub push access to #{@branch}"]
      end

      def existing_branch
        raise "The branch #{@branch} exists, but its version is not released; delete the branch before the release." unless @finishing

        ["Branch #{@branch} is already pushed; a rerun reuses it"]
      end

      def remote_branch?(name)
        !SourceControl::Git.command('ls-remote', '--heads', @remote, "refs/heads/#{name}").strip.empty?
      end

      def check_push!
        SourceControl::Git.command('push', '--dry-run', '--porcelain', @remote, "HEAD:refs/heads/#{@branch}")
      rescue RuntimeError => e
        raise "GitHub token cannot push to #{@branch}; grant contents: write. #{e.message}"
      end

      def blocked_rules
        blocked_branch(@branch) { |rule| BLOCKERS.include?(rule['type']) && rule.dig('parameters', 'do_not_enforce_on_create') != true }
      end

      def creation
        case allowed?
        when true then 'Verified GitHub Actions may create pull requests'
        when false then raise "GitHub Actions may not create pull requests in this repository; #{SETTING}. #{TAG_ONLY_ADVICE}"
        else "Warning: the token cannot read whether GitHub Actions may create pull requests; #{SETTING}, or the pull request fails after publication. #{TAG_ONLY_ADVICE}"
        end
      end

      # The setting usually needs admin access to read, so nil says that it is unknown.
      def allowed?
        settings = @api.get('actions/permissions/workflow')
        settings['can_approve_pull_request_reviews'] if settings.is_a?(Hash)
      rescue RuntimeError
        nil
      end
    end
  end
end
