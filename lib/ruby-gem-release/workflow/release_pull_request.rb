# frozen_string_literal: true

require_relative '../source_control/git'

module RubyGemRelease
  module Workflow
    # The pull request that brings the commits of a release to its branch, with `branch_updates: :pull_request`.
    class ReleasePullRequest
      UNKNOWN_VERSION = '0.0.0'

      def initialize(git:, host:)
        missing = %i[pull_requests open_pull_request!].reject { |name| host.respond_to?(name) }
        raise ArgumentError, "branch_updates: :pull_request needs a host: that implements #{missing.join(' and ')}" unless missing.empty?

        @git = git
        @host = host
      end

      # Whether this run finishes a release of its own commit. The version is nil when it is not known yet.
      def finishing?(version)
        !version.nil? && @git.finishing?(version)
      end

      # Raises when a new release would come before the last one is merged, because the branch still has the entries
      # and the version of the last one. A run that finishes a release of its own commit needs no merge.
      def check_merged!(version)
        return if finishing?(version)

        last = @git.unmerged_release
        found = last ? pull_requests(last) : []
        raise ArgumentError, unmerged(last, found) if last && found.none? { |item| merged_here?(item) }

        check_includes!(version)
      end

      # Raises when a channel would build on the version of a branch that still waits for its last release.
      def check_channel!(version)
        return if finishing?(version)

        last = @git.unmerged_release
        open = last && pull_requests(last).find { |item| item.open? && item.base == @git.branch }
        raise ArgumentError, "the pull request of the last release #{last.version} is still open: #{open.url}; merge it before the next prerelease channel build" if open
      end

      # Checks the pull request of the last release before a release, or a build of a channel, and returns the lines to report.
      # A token that cannot read pull requests fails here, and not after publication. The version is nil when it is not known yet.
      def preflight(version, channel: nil)
        checked = 'Verified no pull request of an earlier release waits for its merge'
        if channel
          check_channel!(version)
          return [checked]
        end

        @host.pull_requests(SourceControl::Git::PullRequest.branch(version || UNKNOWN_VERSION))
        check_merged!(version)
        ['Skipped branch push checks: the release updates the branch through a pull request', checked]
      end

      # The pull request that an earlier run opened, in any state and to any branch, or nil.
      def existing(release)
        pull_requests(release).first
      end

      # Pushes the checked-out commits and opens the pull request. The commits map each commit to what it does.
      def open!(release, commits:, changelog: nil)
        moved = changelog if changelog && @git.changed_since_source?(changelog)
        warn("Warning: #{moved_changelog(moved, release)}") if moved
        @git.push_release_branch!(release)
        @host.open_pull_request!(branch: SourceControl::Git::PullRequest.branch(release.version), base: @git.branch, title: "Release #{release.version}", body: body(release, commits, moved))
      end

      # Says in every error of the block that the release itself is published, and how to finish it. The error keeps its class,
      # and has the first one as its cause.
      def reporting(release)
        yield
      rescue StandardError => e
        raise e.exception("Release #{release.version} is published, but its pull request could not be opened: #{e.message.delete_suffix('.')}. Run the release again from the same commit to open it."), cause: e
      end

      private

      # A commit from before the merge still has the changelog entries of the last release.
      def check_includes!(version)
        return if version.nil? && @git.release_from(@git.head)

        last = @git.repeated_release
        merges = last ? merges_of(last) : []
        return unless merges.any? && merges.all? { |commit| @git.behind?(commit) }

        raise ArgumentError, "commit #{@git.head} does not include the merge of the last release #{last.version} into #{@git.branch}; run the release from a newer commit of #{@git.branch}"
      end

      # The commits that brought a release to the branch. A maintenance branch can bring the tagged commit after a squash merge.
      def merges_of(release)
        merges = pull_requests(release).select { |item| merged_here?(item) }.map(&:merge_commit)
        @git.merged_into_branch?(release.commit) ? [release.commit, *merges] : merges
      end

      # The branch can have a new name since the merge, or be cut from the branch that the pull request went to.
      def merged_here?(item)
        item.merged? && (item.base == @git.branch || @git.merged_into_branch?(item.merge_commit))
      end

      def pull_requests(release)
        @host.pull_requests(SourceControl::Git::PullRequest.branch(release.version))
      end

      def unmerged(last, found)
        base = @git.branch
        into_base = found.select { |item| item.base == base }
        name = "the pull request of the last release #{last.version}"
        open = into_base.find(&:open?)
        return "#{name} is still open: #{open.url}; merge it before the next release" if open
        return "#{name} was closed without merging: #{into_base.first.url}; reopen and merge it, or merge the tag #{last.tag} into #{base}, before the next release" if into_base.any?

        found.empty? ? missing(last, base) : elsewhere(name, last, found.first, base)
      end

      def missing(last, base)
        "the last release #{last.version} has no pull request from #{SourceControl::Git::PullRequest.branch(last.version)} into #{base}; " \
          "run the release of #{last.version} again from commit #{last.source} to open it, and merge it before the next release"
      end

      def elsewhere(name, last, found, base)
        "#{name} does not go to #{base}: #{found.url}; #{"change its base to #{base} and merge it, or " if found.open?}merge the tag #{last.tag} into #{base}, before the next release"
      end

      def body(release, commits, moved)
        <<~MARKDOWN + (moved ? "\n> [!WARNING]\n> #{moved_changelog(moved, release)}\n" : '')
          This pull request brings release #{release.version} to `#{@git.branch}`. The release is already published.

          #{commits.map { |commit, change| "- #{commit} #{change}" }.join("\n")}

          Merge it before the next release. Any merge method works.
        MARKDOWN
      end

      def moved_changelog(path, release)
        "`#{path}` changed on `#{@git.branch}` after the source commit of this release. An entry that was added since then can merge into the #{release.version} section; move it before merging."
      end
    end
  end
end
