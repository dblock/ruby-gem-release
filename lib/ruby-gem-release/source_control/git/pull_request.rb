# frozen_string_literal: true

module RubyGemRelease
  module SourceControl
    class Git
      # Releases with `branch_updates: :pull_request`, which push their tag, and then a `release/` branch for a pull request.
      module PullRequest
        RELEASE_BRANCHES = 'release'

        # The branch that the pull request of a version comes from.
        def self.branch(version)
          "#{RELEASE_BRANCHES}/#{Version::Channel.tag(version)}"
        end

        def pull_request?
          branch_updates == :pull_request
        end

        # Whether the version has a tag that was made from the checked-out commit, so this run finishes its release.
        def finishing?(version)
          rerun?(version)
        end

        # The last release of the branch when a pull request must still bring its commit there, or nil.
        def unmerged_release
          release = release_history.of(fetched_head).max_by(&:number)
          release if release && release.updates == ReleaseHistory::PULL_REQUEST && !ancestor?(release.commit, remote_head)
        end

        # The last release of the branch whose source commit is before or after the checked-out commit, or nil. Without the merge
        # of that release, the checked-out commit still lists its changelog entries as unreleased. Other releases, such as one of a
        # maintenance branch that was merged back, are on another line.
        def repeated_release
          release_history.of(fetched_head).sort_by(&:number).reverse.find { |release| ancestor?(head, release.source) || ancestor?(release.source, head) }
        end

        # Whether the branch has a commit, which a pull request can also have merged into another branch.
        def merged_into_branch?(commit)
          return false if commit.nil?

          _output, _error, status = Open3.capture3('git', 'cat-file', '-e', "#{commit}^{commit}")
          status.success? && ancestor?(commit, fetched_head)
        end

        # Whether the branch has a commit that the checked-out commit does not include.
        def behind?(commit)
          merged_into_branch?(commit) && !ancestor?(commit, head)
        end

        # Whether the checked-out commit adds anything to the branch.
        def ahead?
          !ancestor?(head, fetched_head)
        end

        # Whether a file of the branch changed after the commit that is released.
        def changed_since_source?(path)
          !run('diff', '--name-only', source_commit, fetched_head, '--', path).strip.empty?
        end

        # Pushes the checked-out commit to the branch of the pull request, which must be missing or already at that commit.
        def push_release_branch!(release)
          name = PullRequest.branch(release.version)
          raise ArgumentError, "a release pull request needs a branch of its own, but the release runs from #{name}" if name == branch

          check_release_commit!(release)
          existing = remote_branch(name)
          return if existing == head
          raise foreign_commits(name) if existing

          create_release_branch(name)
        end

        private

        def source_commit
          @source_commit || ENV.fetch('SOURCE_COMMIT')
        end

        # An empty lease only creates the branch, and never moves one.
        def create_release_branch(name)
          run('push', "--force-with-lease=refs/heads/#{name}:", @remote, "HEAD:refs/heads/#{name}")
        rescue RuntimeError => e
          raise "the release cannot push the branch #{name}; grant contents: write, and check the rules of the repository. #{e.message}" unless remote_branch(name) == head
        end

        def foreign_commits(name)
          "the branch #{name} has commits that this release did not make; delete it, and run the release again to open its pull request"
        end

        # Raises when the branch of the pull request exists before its version is released.
        def check_free_release_branch!(version)
          return unless pull_request?

          name = PullRequest.branch(version)
          raise ArgumentError, "the branch #{name} exists, but #{version} is not released; delete the branch before the release" if remote_branch(name)
        end

        # The commit after a release on the branch of its pull request, or nil.
        def iteration_on_release_branch(release)
          name = PullRequest.branch(release.version)
          existing = remote_branch(name)
          return if existing.nil? || existing == head

          run('fetch', @remote, "refs/heads/#{name}")
          raise foreign_commits(name) unless parents(existing) == [head]

          existing
        end

        def remote_branch(name)
          run('ls-remote', '--heads', @remote, "refs/heads/#{name}").split.first
        end
      end
    end
  end
end
