# frozen_string_literal: true

require_relative '../github_api'
require_relative 'rulesets'

module RubyGemRelease
  module Workflow
    # Recommends how releases update their branches, to the person who sets them up. It never changes the setting.
    # The API client uses that person's token, so what it can bypass says nothing about the release token.
    class BranchUpdatesAdvice
      include Rulesets

      TAG_ONLY = 'A release with branch-updates set to none pushes only its tag and needs no push to the branch'
      # Everything that releases through pull requests need.
      PULL_REQUEST_SETUP = 'set branch-updates to pull-request, grant pull-requests: write to the release job, ' \
                           'and allow GitHub Actions to create pull requests in the Actions settings of the repository'
      # The rules that only ask for a pull request, or for what one goes through before it merges.
      PULL_REQUEST_SATISFIES = %w[pull_request required_status_checks required_deployments merge_queue].freeze
      # A branch of a release pull request, for reading the rules when the version is unknown.
      NEW_BRANCH = 'release/v0.0.0-preflight'
      # Classic branch protection, by the names of the ruleset rules where there is one.
      CLASSIC = {
        'pull_request' => ->(protection) { protection['required_pull_request_reviews'] },
        'required_status_checks' => ->(protection) { protection['required_status_checks'] },
        'required_signatures' => ->(protection) { protection.dig('required_signatures', 'enabled') },
        'push restrictions' => ->(protection) { protection['restrictions'] },
        'a locked branch' => ->(protection) { protection.dig('lock_branch', 'enabled') }
      }.freeze

      # The rule types that a release does not satisfy through a pull request either.
      def self.refused(types)
        types - PULL_REQUEST_SATISFIES
      end

      # updates: is the branch_updates: setting, and branches: are the release branches, or empty for the default branch.
      def initialize(updates:, branches: [], api: GitHubAPI.new)
        @updates = updates
        @branches = Array(branches)
        @api = api
      end

      # One message for each branch whose rules do not fit the setting.
      def messages
        # A release that never changes a branch fits any rule of it.
        return [] if @updates == :none

        branches = @branches.empty? ? [fetch('').fetch('default_branch')] : @branches
        messages = branches.filter_map { |branch| advice(branch) }
        messages.push(refused_branch).compact
      end

      private

      # A branch that cannot be read, such as one that does not exist yet, does not hide the advice about the others.
      def advice(branch)
        @updates == :pull_request ? pull_request_advice(branch) : push_advice(branch)
      rescue RuntimeError => e
        "Could not read the rules of #{branch}, so check them yourself. #{e.message}"
      end

      def pull_request_advice(branch)
        classic = classic(branch)
        refused = self.class.refused((rules(branch) + classic.to_a).uniq)
        return "#{branch} requires #{refused.join(', ')}, which a release pull request does not satisfy. #{TAG_ONLY}." unless refused.empty?

        "#{branch} has branch protection, which needs admin access to read. Check that a pull request satisfies it." if classic.nil?
      end

      # The rules of the branches that release pull requests come from, whatever branch they release.
      def refused_branch
        return if @updates != :pull_request || new_branch_rules.empty?

        "The rules of release/ branches require #{new_branch_rules.join(', ')}. " \
          "Unless the release token bypasses that, they refuse the branch of the release pull request. #{TAG_ONLY}."
      end

      def push_advice(branch)
        rules = rules(branch)
        classic = classic(branch)
        return unreadable(branch) if classic.nil? && rules.empty?

        types = (rules + classic.to_a).uniq
        return if types.empty?

        "#{branch} requires #{types.join(', ')}. Unless the release token bypasses that, #{alternative(types)}. #{confirmation(rules, classic)} #{TAG_ONLY}."
      end

      def unreadable(branch)
        "#{branch} has branch protection, which needs admin access to read. If it requires pull requests or status checks, #{PULL_REQUEST_SETUP}. #{TAG_ONLY}."
      end

      def alternative(types)
        refused = self.class.refused(types)
        return "neither a push nor a pull request of a release satisfies #{refused.join(', ')}" unless refused.empty?
        return PULL_REQUEST_SETUP if new_branch_rules.empty?

        "#{PULL_REQUEST_SETUP}. The rules of release/ branches must allow the branch of the pull request too, and they require #{new_branch_rules.join(', ')}"
      end

      def confirmation(rules, classic)
        return 'The first dry run confirms it.' if classic && classic.empty?
        return 'A dry run cannot confirm it, because the release token cannot read classic branch protection.' if rules.empty?

        'The first dry run confirms it for rulesets, but not for classic branch protection.'
      end

      def rules(branch)
        push_blockers(branch).values.flatten.uniq
      end

      def new_branch_rules
        @new_branch_rules ||= new_branch_blockers(NEW_BRANCH).values.flatten.uniq
      end

      # What classic protection requires of a push to the branch, or nil when the token may not read it.
      def classic(branch)
        path = "branches/#{escape(branch)}"
        return [] unless classic_protection?(fetch(path))

        code, protection = @api.lookup("#{path}/protection")
        case code
        when '200' then CLASSIC.select { |_type, required| required.call(protection) }.keys
        when '403', '404' then [] if protection['message'] == 'Branch not protected'
        else raise "GitHub API request failed (HTTP #{code}): #{protection['message']}"
        end
      end

      def fetch(path)
        @api.get(path) || raise("GitHub has no #{path.empty? ? 'such repository' : path}, or the token cannot read it.")
      end
    end
  end
end
