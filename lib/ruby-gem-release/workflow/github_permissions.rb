# frozen_string_literal: true

require_relative '../github_api'
require_relative '../source_control/git'
require_relative 'branch_updates_advice'
require_relative 'rulesets'

module RubyGemRelease
  module Workflow
    # Checks that the job's GitHub token can push release commits and tags,
    # without sending any objects or changing refs.
    class GitHubPermissions
      include Rulesets

      # The remote rejected a push because the branch has commits that the checkout lacks.
      class MovedBranch < RuntimeError; end

      TAG_BLOCKERS = %w[creation required_signatures].freeze
      # A floating tag is also updated in place.
      FLOATING_TAG_BLOCKERS = %w[creation update non_fast_forward required_signatures].freeze
      PUSHES = %i[branch tag].freeze

      # Checks that the token can create a GitHub Release. That needs contents: write, as a push does, so the
      # dry run of a push to a tag that does not exist shows it.
      def self.check_release!(tag:, remote: 'origin')
        SourceControl::Git.command('push', '--dry-run', '--porcelain', remote, "HEAD:refs/tags/#{tag}")
        'Verified GitHub access to create the GitHub Release'
      rescue RuntimeError => e
        raise "GitHub token cannot create the GitHub Release; grant contents: write. #{e.message}"
      end

      # push: :branch checks the branch and any tag; push: :tag, as for a prerelease channel run or a tag-only release, checks only the tag.
      # advise: says that the workflow has a branch_updates: setting to recommend.
      def initialize(branch:, tag: nil, api: GitHubAPI.new, remote: 'origin', push: :branch, floating_tags: [], advise: false)
        raise ArgumentError, 'a default branch is required to check GitHub permissions' if branch.to_s.empty?
        raise ArgumentError, 'push must be :branch or :tag' unless PUSHES.include?(push)
        raise ArgumentError, 'a tag is required to check tag-only permissions' if push == :tag && tag.to_s.empty?

        @branch = branch
        @tag = tag
        @tag_only = push == :tag
        @api = api
        @remote = remote
        @floating_tags = floating_tags
        @advise = advise
      end

      def check!
        return ["Tag #{@tag} is already pushed; a rerun reuses it"] if @tag_only && pushed_tag?

        check_push!
        branch_rules = @tag_only ? {} : blocked_branch(@branch, push_blockers(@branch))
        failures = branch_rules.keys + blocked_tag_rules
        raise "GitHub rules would reject the release push: #{failures.join('; ')}#{advice(branch_rules.values.flatten.uniq)}" unless failures.empty?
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

      # The settings that get past the rule types that refuse a push to the branch.
      def advice(types)
        ". #{pull_request_advice(types)}. #{BranchUpdatesAdvice::TAG_ONLY}." if @advise && types.any?
      end

      def pull_request_advice(types)
        refused = BranchUpdatesAdvice.refused(types)
        return "A release with branch-updates set to pull-request does not satisfy #{refused.join(', ')} either" unless refused.empty?

        head = blocked_pull_request_branch
        return "A pull request satisfies the rules of #{@branch}: #{BranchUpdatesAdvice::PULL_REQUEST_SETUP}" if head.empty?

        "A release with branch-updates set to pull-request would not help, because GitHub rules would also reject the branch of its pull request: #{head.join('; ')}"
      end

      # This only words the advice, so a failed lookup must not hide the refusal.
      def blocked_pull_request_branch
        branch = @tag ? "release/#{@tag}" : BranchUpdatesAdvice::NEW_BRANCH
        blocked_branch(branch, new_branch_blockers(branch)).keys
      rescue RuntimeError
        []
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

      def matches?(ruleset, ref)
        names = ruleset.dig('conditions', 'ref_name') || {}
        included = Array(names['include']).any? { |pattern| pattern == '~ALL' || File.fnmatch?(pattern, ref) }
        included && Array(names['exclude']).none? { |pattern| File.fnmatch?(pattern, ref) }
      end

      def warnings
        branch = @api.get("branches/#{escape(@branch)}")
        return [] unless branch.is_a?(Hash) && classic_protection?(branch)

        warning = "Warning: #{@branch} has branch protection, which needs admin access to read; confirm the release token may push to it, " \
                  'since a dry run cannot and a refused push fails after publication.'
        advice = "If it requires pull requests or status checks, #{BranchUpdatesAdvice::PULL_REQUEST_SETUP}. #{BranchUpdatesAdvice::TAG_ONLY}." if @advise
        [[warning, advice].compact.join(' ')]
      end
    end
  end
end
