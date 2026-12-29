# frozen_string_literal: true

module RubyGemRelease
  module SourceControl
    class Git
      # Releases with `branch_updates: :none`, which push only their tag and leave the branch unchanged.
      module TagOnly
        def tag_only?
          branch_updates == :none
        end

        # The stable release already made from a commit, or nil. Without a version, it is the highest one.
        def release_from(commit, version: nil)
          released = release_history.from(commit).select(&:stable?)
          version ? released.find { |release| release.version == version } : released.max_by(&:number)
        end

        private

        # A channel build never changes the branch, whatever the setting is.
        def pushes_only_tag?
          tag_only? || !channel.nil?
        end

        # Raises when a tag that is not a rerun of this release has the version.
        def check_free_tag!(version)
          return unless tag_only? && tag_commit(version)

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
