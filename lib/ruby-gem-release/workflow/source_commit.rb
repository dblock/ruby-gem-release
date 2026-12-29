# frozen_string_literal: true

require_relative '../source_control/git'

module RubyGemRelease
  module Workflow
    # The tag_updates: setting of the standard workflow, and what it means with :none, when the tag is on the source commit.
    module SourceCommit
      # :commit tags a commit with the version, references, and changelog of the release; :none tags the source commit and edits nothing.
      attr_reader :tag_updates

      def source_commit?
        @tag_updates == :none
      end

      private

      def configure_tag_updates!(tag_updates)
        SourceControl::Git::SourceCommit.check!(tag_updates, @branch_updates)
        @tag_updates = tag_updates
      end

      # The settings that differ from the defaults, as keywords of Git and Environment.
      def git_options
        { branch_updates: @branch_updates, tag_updates: @tag_updates }.reject { |name, value| value == { branch_updates: :push, tag_updates: :commit }.fetch(name) }
      end

      # The version file keeps its own version when the release edits nothing.
      def set_version!(release)
        @version.set!(release.version) unless source_commit?
      end

      def prepared_version(release)
        source_commit? ? release.version : @version.read
      end
    end
  end
end
