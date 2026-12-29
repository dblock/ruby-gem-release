# frozen_string_literal: true

module RubyGemRelease
  module SourceControl
    class Git
      # Releases that tag the source commit as it is, with `tag_updates: :none`.
      module SourceCommit
        # What a release tags: a commit with its edits, or the source commit.
        TAG_UPDATES = %i[commit none].freeze
        TAG_UPDATES_MESSAGE = 'tag_updates must be :commit or :none'
        BRANCH_MESSAGE = 'tag_updates: :none releases the source commit as it is, so branch_updates must be :none'

        # Raises unless the two settings are valid together.
        def self.check!(tag_updates, branch_updates)
          raise ArgumentError, TAG_UPDATES_MESSAGE unless TAG_UPDATES.include?(tag_updates)
          raise ArgumentError, BRANCH_MESSAGE if tag_updates == :none && branch_updates != :none
        end

        def source_commit?
          tag_updates == :none
        end

        # Raises when the release, a check, or a test changed a tracked file, or added one that Git does not ignore.
        def check_unchanged!
          files = preparation.changed_files
          return if files.empty?

          raise ArgumentError, "tag_updates: :none releases the source commit as it is, but these files changed:\n#{files.join("\n")}\nCommit the changes before the release, or ignore generated files."
        end

        private

        # The release is the checked-out commit, so an existing tag at another commit is not this release.
        def commit_nothing!
          check_unchanged!
          preparation.clear!
          head
        end

        # Whether a tag at a commit is a release of the current setting. After a change of the setting, a source commit
        # gets a new build, because the tag of the other one has other files.
        def released_as_set?(tag, tagged, source)
          return tagged == source if source_commit?

          tagged != source && released_from(tag) == source
        end
      end
    end
  end
end
