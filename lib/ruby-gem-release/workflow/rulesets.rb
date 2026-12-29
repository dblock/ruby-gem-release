# frozen_string_literal: true

module RubyGemRelease
  module Workflow
    # Reads GitHub rulesets through the API client of the class, and says which ones would reject a push.
    module Rulesets
      BYPASS = %w[always exempt].freeze

      private

      # The rulesets that the token cannot bypass, with the rules of the branch that the block selects.
      def blocked_branch(branch, &)
        rules = Array(@api.get("rules/branches/#{branch}")).select(&)
        rules.group_by { |rule| rule['ruleset_id'] }.filter_map do |id, matched|
          ruleset = ruleset(id)
          blocked(ruleset, id, "branch #{branch}", matched.map { |rule| rule['type'] }.uniq) unless bypass?(ruleset)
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
