# frozen_string_literal: true

require_relative '../github_api'
require_relative '../source_control/git'

module RubyGemRelease
  module Workflow
    # Checks that the job's GitHub token can push release commits and tags,
    # without sending any objects or changing refs.
    class GitHubPermissions
      # The remote rejected a push because the branch has commits that the checkout lacks.
      class MovedBranch < RuntimeError; end

      BRANCH_BLOCKERS = %w[pull_request required_status_checks required_signatures update required_deployments merge_queue].freeze
      TAG_BLOCKERS = %w[creation required_signatures].freeze
      # A floating tag is also updated in place.
      FLOATING_TAG_BLOCKERS = %w[creation update non_fast_forward required_signatures].freeze
      BYPASS = %w[always exempt].freeze

      PUSHES = %i[branch tag].freeze

      # push: :branch checks the branch and any tag; push: :tag, as for a prerelease channel run, checks only the tag.
      def initialize(branch:, tag: nil, api: GitHubAPI.new, remote: 'origin', push: :branch, floating_tags: [])
        raise ArgumentError, 'a default branch is required to check GitHub permissions' if branch.to_s.empty?
        raise ArgumentError, 'push must be :branch or :tag' unless PUSHES.include?(push)
        raise ArgumentError, 'a tag is required to check tag-only permissions' if push == :tag && tag.to_s.empty?

        @branch = branch
        @tag = tag
        @tag_only = push == :tag
        @api = api
        @remote = remote
        @floating_tags = floating_tags
      end

      def check!
        return ["Tag #{@tag} is already pushed; a rerun reuses it"] if @tag_only && pushed_tag?

        check_push!
        failures = (@tag_only ? [] : blocked_branch_rules) + blocked_tag_rules
        raise "GitHub rules would reject the release push: #{failures.join('; ')}" unless failures.empty?
        return ["Verified GitHub push access to tag #{@tag}"] if @tag_only

        ["Verified GitHub push access to #{@branch}#{" and tag #{@tag}" if @tag}", *warnings]
      end

      private

      # A rerun of a channel build finds its tag already pushed, and pushes nothing new.
      def pushed_tag?
        !SourceControl::Git.command('ls-remote', '--tags', @remote, "refs/tags/#{@tag}").strip.empty?
      end

      def check_push!
        return dry_run!("HEAD:refs/tags/#{@tag}") if @tag_only

        begin
          dry_run!("HEAD:refs/heads/#{@branch}")
        rescue MovedBranch => e
          raise moved_branch(e) unless released_from_head?

          # A rerun has nothing to push from HEAD, so pushing the branch's own head checks access.
          dry_run!("FETCH_HEAD:refs/heads/#{@branch}")
        end
      end

      def dry_run!(refspec)
        SourceControl::Git.command('push', '--dry-run', '--porcelain', @remote, refspec)
      rescue RuntimeError => e
        raise MovedBranch, e.message if !@tag_only && e.message.match?(/\((?:non-fast-forward|fetch first)\)/)

        raise "GitHub token cannot push to #{@tag_only ? "tag #{@tag}" : @branch}; grant contents: write. #{e.message}"
      end

      # A tagged commit on the branch that was made from HEAD shows that HEAD was already released.
      def released_from_head?
        children = branch_children(SourceControl::Git.command('rev-parse', 'HEAD').strip)
        tagged = SourceControl::Git.command('ls-remote', '--tags', @remote, 'refs/tags/v*').lines.map { |line| line.split.first }
        children.intersect?(tagged)
      end

      def branch_children(head)
        SourceControl::Git.command('fetch', @remote, "refs/heads/#{@branch}")
        commits = SourceControl::Git.command('rev-list', '--parents', "#{head}..FETCH_HEAD").lines.map(&:split)
        commits.filter_map { |commit, *parents| commit if parents.include?(head) }
      end

      def moved_branch(error)
        "#{@branch} has moved past the checked-out commit, and no pushed release tag shows that this is a rerun. " \
          'If the gem is already published, recover by hand as docs/actions/release.md describes; ' \
          "otherwise start a new run from the latest commit. #{error.message}"
      end

      def blocked_branch_rules
        rules = Array(@api.get("rules/branches/#{@branch}")).select { |rule| BRANCH_BLOCKERS.include?(rule['type']) }
        rules.group_by { |rule| rule['ruleset_id'] }.filter_map do |id, matched|
          ruleset = ruleset(id)
          blocked(ruleset, id, "branch #{@branch}", matched.map { |rule| rule['type'] }.uniq) unless bypass?(ruleset)
        end
      end

      def blocked_tag_rules
        tags = pushed_tags
        return [] if tags.empty?

        Array(@api.get('rulesets?includes_parents=true&targets=tag')).flat_map do |summary|
          ruleset = ruleset(summary['id'])
          bypass?(ruleset) ? [] : blocked_tags(tags, ruleset, summary['id'])
        end
      end

      # Each tag the release creates or moves, with the rule types that would block it.
      def pushed_tags
        floating = @floating_tags.to_h { |name| [name, FLOATING_TAG_BLOCKERS] }
        @tag ? { @tag => TAG_BLOCKERS }.merge(floating) : floating
      end

      def blocked_tags(tags, ruleset, id)
        tags.filter_map do |tag, blockers|
          types = tag_blockers(ruleset, tag, blockers)
          blocked(ruleset, id, "tag #{tag}", types) unless types.empty?
        end
      end

      def tag_blockers(ruleset, tag, blockers)
        return [] unless ruleset && ruleset['enforcement'] == 'active' && matches?(ruleset, "refs/tags/#{tag}")

        Array(ruleset['rules']).map { |rule| rule['type'] } & blockers
      end

      def ruleset(id)
        @api.get("rulesets/#{id}?includes_parents=true")
      end

      def bypass?(ruleset)
        ruleset && BYPASS.include?(ruleset['current_user_can_bypass'])
      end

      def matches?(ruleset, ref)
        names = ruleset.dig('conditions', 'ref_name') || {}
        included = Array(names['include']).any? { |pattern| pattern == '~ALL' || File.fnmatch?(pattern, ref) }
        included && Array(names['exclude']).none? { |pattern| File.fnmatch?(pattern, ref) }
      end

      def blocked(ruleset, id, ref, types)
        name = ruleset && ruleset['name']
        "#{ref}: #{name ? "ruleset #{name.inspect}" : "ruleset #{id}"} requires #{types.join(', ')}"
      end

      def warnings
        branch = @api.get("branches/#{@branch}")
        return [] unless branch.is_a?(Hash) && branch['protected']

        ["Warning: #{@branch} has branch protection; its push restrictions are not readable without admin access, so confirm the release token may push to it"]
      end
    end
  end
end
