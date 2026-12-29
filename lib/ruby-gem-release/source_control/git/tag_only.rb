# frozen_string_literal: true

module RubyGemRelease
  module SourceControl
    class Git
      # Releases that push only their tag. With `branch_updates: :none`, nothing else happens to the branch.
      module TagOnly
        def tag_only?
          branch_updates == :none
        end

        # The release of a version already made from a commit, or nil. Without a version, it is the highest stable one.
        def release_from(commit, version: nil)
          released = release_history.from(commit)
          released = released.select { |release| release.commit == commit } if source_commit?
          version ? released.find { |release| release.version == version } : released.select(&:stable?).max_by(&:number)
        end

        private

        # Whether the setting keeps the release commit off the branch until someone merges it, if ever.
        def off_branch?
          branch_updates != :push
        end

        # A channel build never changes the branch, whatever the setting is.
        def pushes_only_tag?
          off_branch? || !channel.nil?
        end

        # Raises when a tag that is not a rerun of this release has the version.
        def check_free_tag!(version)
          return unless off_branch? && tag_commit(version)

          tag = tag_name(version)
          raise ArgumentError, "#{tag} is already released from another commit; release a higher version" if remote_tag(version)

          raise ArgumentError, "tag #{tag} is only in this checkout, at a commit that is not this release; " \
                               "check that this version is not published, then remove the tag with `git tag --delete #{tag}`"
        end

        # Checks the remote tag before anything is published. Returns :pushed when it is already at this release.
        def check_release_tag!(release)
          existing = remote_tag(release.version)
          return :new if existing.nil?
          return :pushed if existing == head

          raise "Tag #{tag_name(release.version)} already exists for another build; another run created it meanwhile, " \
                'so run releases one at a time with a concurrency group and try again'
        end

        def push_release_tag!(release)
          return if check_release_tag!(release) == :pushed
          raise advanced unless release_current?(nil)

          run('push', @remote, "refs/tags/#{tag_name(release.version)}")
        end
      end
    end
  end
end
