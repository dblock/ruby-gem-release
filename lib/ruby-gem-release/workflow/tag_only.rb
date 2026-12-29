# frozen_string_literal: true

require_relative '../source_control/git'

module RubyGemRelease
  module Workflow
    # The branch_updates: setting of the standard workflow, and what it means with :none, when a release pushes only its tag.
    module TagOnly
      DEFAULT_NEXT_VERSION = Object.new.freeze

      # Raises unless the changelog on the branch already has the section of the version, because the release does not add it there.
      def self.check_dated!(changelog, version)
        return if changelog.released?(version)

        raise ArgumentError, "the changelog has no dated section for #{version}, and a tag-only release does not date it on the branch; date it in a pull request first"
      end

      # :push pushes the release commits to the branch; :pull_request opens a pull request with them; :none pushes only the tag.
      attr_reader :branch_updates

      def tag_only?
        @branch_updates == :none
      end

      # What preflight checks for the setting, as keywords of Preflight.
      def branch_update_checks
        return { tag_only: true, dated_changelog: dated_changelog } if tag_only?

        pull_request? ? { pull_request: pull_request, semantic: semantic? } : { advise: true }
      end

      # The changelog that must already have a dated section for the released version, or nil.
      def dated_changelog
        @changelog if tag_only? && channel.nil? && handwritten_changelog?
      end

      private

      # Whether commits choose the version.
      def semantic?
        false
      end

      # Returns the next version setting, whose default depends on the branch updates.
      def configure_branch_updates!(branch_updates, tag_updates, next_version)
        raise ArgumentError, SourceControl::Git::BRANCH_UPDATES_MESSAGE unless SourceControl::Git::BRANCH_UPDATES.include?(branch_updates)

        @branch_updates = branch_updates
        configure_tag_updates!(tag_updates)
        return tag_only? ? nil : :patch if next_version.equal?(DEFAULT_NEXT_VERSION)
        raise ArgumentError, 'next_version must be nil with branch_updates: :none, because the branch does not change' if tag_only? && !next_version.nil?

        next_version
      end

      def check_git_updates!
        check_git_setting!(:branch_updates, @branch_updates, :push)
        check_git_setting!(:tag_updates, @tag_updates, :commit)
      end

      def check_git_setting!(name, value, default)
        configured = @git.respond_to?(name) ? @git.public_send(name) : default
        return if configured == value

        raise ArgumentError, "#{name}: #{value.inspect} needs a git: object with the same #{name}, but it has #{configured.inspect}"
      end

      def handwritten_changelog?
        !@changelog.nil? && !notes_generator?
      end
    end
  end
end
