# frozen_string_literal: true

require_relative 'release_pull_request'

module RubyGemRelease
  module Workflow
    # The part of the standard workflow that runs with `branch_updates: :pull_request`.
    module PullRequests
      def pull_request?
        @branch_updates == :pull_request
      end

      # What checks and opens the pull request of a release, or nil with another setting.
      def pull_request
        @pull_request ||= ReleasePullRequest.new(git: @git, host: @host) if pull_request?
      end

      private

      # Comes before any edit, like the other checks of a new version.
      def check_last_pull_request!(version)
        return unless pull_request?

        channel ? pull_request.check_channel!(version) : pull_request.check_merged!(version)
      end

      # Prepares the next development iteration and opens the pull request, unless an earlier run opened it.
      def propose_release(ctx)
        pull_request.reporting(ctx.release) { propose(ctx) }
      end

      def propose(ctx)
        found = pull_request.existing(ctx.release)
        return finish_proposed(ctx, found) if found

        commits = release_commit(ctx.release)
        return puts("The branch already has release #{ctx.release.version}, so there is no pull request.") if commits.any? && !@git.ahead?

        propose_commits(ctx, commits)
      end

      def propose_commits(ctx, commits)
        next_version = commit_next(ctx, commits) if @next_version
        open_pull_request(ctx.release, commits)
        ctx.record_next_version!(next_version) if next_version
      end

      # Prepares the next version again without a commit, because the pull request already has it and the callbacks need it.
      def finish_proposed(ctx, found)
        report_pull_request(found)
        ctx.record_next_version!(stage_next!(ctx).release.next_version) if @next_version
      end

      def open_pull_request(release, commits)
        return puts('The release and the next development version change nothing, so there is no pull request.') if commits.empty?

        report_pull_request(pull_request.open!(release, commits: commits, changelog: changelog_path))
      end

      # The tagged release commit and what it does, or nothing when the release changed no file and tagged its source commit.
      def release_commit(release)
        commit = @git.tag_commit(release.version)
        commit == @provider.fetch('SOURCE_COMMIT') ? {} : { commit => "is the release commit, tagged `v#{release.version}`." }
      end

      def commit_next(ctx, commits)
        next_ctx = stage_next!(ctx)
        run_stage(:commit_next, next_ctx) { @git.commit_next!(next_ctx.release) }
        next_version = next_ctx.release.next_version
        commits[@git.head] = "prepares #{next_version} development."
        next_version
      end

      def changelog_path
        @changelog.path if @changelog.respond_to?(:path)
      end

      def report_pull_request(found)
        @provider.output('pull-request', found.url)
        puts("Pull request: #{found.url}")
      end
    end
  end
end
