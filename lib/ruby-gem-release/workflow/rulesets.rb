# frozen_string_literal: true

require 'erb'

module RubyGemRelease
  module Workflow
    # Reads GitHub rulesets through the API client of the class, and says which ones would reject a push.
    module Rulesets
      BYPASS = %w[always exempt].freeze
      # The rules that refuse a direct push of the release commits.
      PUSH_BLOCKERS = %w[pull_request required_status_checks required_signatures update required_deployments merge_queue].freeze
      # The rules that refuse the new branch of a release pull request.
      NEW_BRANCH_BLOCKERS = %w[creation required_signatures required_status_checks required_deployments].freeze

      private

      # The rule types that refuse a direct push to the branch, by the ID of their ruleset.
      def push_blockers(branch)
        rule_types(branch) { |rule| PUSH_BLOCKERS.include?(rule['type']) }
      end

      # The rule types that refuse creating the branch, by the ID of their ruleset.
      def new_branch_blockers(branch)
        rule_types(branch) { |rule| NEW_BRANCH_BLOCKERS.include?(rule['type']) && rule.dig('parameters', 'do_not_enforce_on_create') != true }
      end

      def rule_types(branch, &)
        rules = Array(@api.get("rules/branches/#{escape(branch)}")).select(&)
        rules.group_by { |rule| rule['ruleset_id'] }.transform_values { |matched| matched.map { |rule| rule['type'] }.uniq }
      end

      # Whether classic branch protection covers the branch. Rulesets alone also mark a branch as protected.
      def classic_protection?(branch)
        branch['protected'] && branch.dig('protection', 'enabled') != false
      end

      # A branch name in a path of the API, such as fix%231 for fix#1.
      def escape(branch)
        branch.split('/').map { |part| ERB::Util.url_encode(part) }.join('/')
      end

      # Leaves out the rulesets that the token can bypass, and returns the others as messages with their rule types.
      def blocked_branch(branch, blockers)
        blockers.each_with_object({}) do |(id, types), found|
          ruleset = ruleset(id)
          found[blocked(ruleset, id, "branch #{branch}", types)] = types unless bypass?(ruleset)
        end
      end

      def ruleset(id)
        @api.get("rulesets/#{id}?includes_parents=true")
      end

      def bypass?(ruleset)
        ruleset && BYPASS.include?(ruleset['current_user_can_bypass'])
      end

      def blocked(ruleset, id, ref, types)
        name = ruleset && ruleset['name']
        "#{ref}: #{name ? "ruleset #{name.inspect}" : "ruleset #{id}"} requires #{types.join(', ')}"
      end
    end
  end
end
