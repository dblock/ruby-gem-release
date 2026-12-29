# frozen_string_literal: true

module RubyGemRelease
  module SourceControl
    class Git
      # The commits that a release makes. A command or a hook must not add its own, or go back to an older one, because
      # everything that is published must be built from the commit that the tag names.
      module ReleaseCommit
        # Raises unless HEAD is the source commit, or the release that an earlier step or run made from it.
        def check_source!(release)
          source = @source_commit || ENV.fetch('SOURCE_COMMIT', nil)
          return if source.nil? || [source, tag_commit(release.version)].include?(head) || made_from?(source, release_message(release))

          raise moved(source, 'which is the source commit of this release')
        end

        # Raises unless HEAD is the last commit that this release made. Each step runs in a new process, so without one it is the tag.
        def check_release_commit!(release)
          expected = @last_commit || tag_commit(release.version)
          return if expected.nil? || head == expected || (@last_commit.nil? && next_commit?(release))

          raise moved(expected, 'which is the last commit of this release')
        end

        private

        # Whether HEAD is the commit that this release made from another one, in a step that failed later and runs again.
        def made_from?(parent, message)
          parents(head) == [parent] && run('log', '-1', '--format=%B', 'HEAD').strip == message
        end

        def next_commit?(release)
          released = tag_commit(release.version)
          !release.next_version.to_s.empty? && !released.nil? && made_from?(released, next_message(release))
        end

        def release_message(release)
          ReleaseHistory.message("Prepare release #{release.version}", channel ? :push : branch_updates)
        end

        def next_message(release)
          "Prepare next development iteration, #{release.next_version}"
        end

        def moved(expected, role)
          "A command or a hook moved HEAD from #{expected[0, 7]}, #{role}, to #{head[0, 7]}. " \
            'Do not commit or reset in hooks. Remove a commit that they left on the branch before running again.'
        end

        def check_tag!(release)
          tagged = tag_commit(release.version)
          return if @next_commit_parent || tagged.nil? || tagged == head

          raise "A command or a hook moved the tag #{tag_name(release.version)} to #{tagged[0, 7]}, but the release is #{head[0, 7]}."
        end

        def commit_release(release)
          existing = tag_commit(release.version)
          return reuse_release!(existing) if existing

          commit_changes(release_message(release), required: false)
        end
      end
    end
  end
end
