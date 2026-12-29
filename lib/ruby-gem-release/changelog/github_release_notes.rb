# frozen_string_literal: true

require_relative '../github_api'
require_relative 'release_pull_requests'
require 'open3'
require 'rubygems/version'
require_relative '../version/channel'
require_relative '../source_control/release_history'

module RubyGemRelease
  module Changelog
    # GitHub's release notes generated from merged pull requests, instead of a changelog file.
    # The standard workflow generates them once during preparation and records them in the release state.
    class GitHubReleaseNotes
      REPOSITORY = %r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z}
      FULL_CHANGELOG = /^[ \t]*\*\*Full Changelog\*\*.*$/
      HTML_COMMENT = /<!--.*?-->/m
      HEADING = /^[ \t]{0,3}\#{1,6}(?:[ \t].*)?$/

      def initialize(repository: nil, api: nil, history: PreviousRelease.new, **handwritten)
        raise ArgumentError, "GitHub release notes do not use a changelog file and do not accept #{handwritten.keys.join(', ')}" unless handwritten.empty?
        raise ArgumentError, 'repository must be OWNER/REPO' unless repository.nil? || (repository.is_a?(String) && REPOSITORY.match?(repository))

        @api = api || GitHubAPI.new(repository: repository || ENV.fetch('GITHUB_REPOSITORY', nil))
        @history = history
      end

      # Calls the generate-notes API once, bounded by the source commit and the last reachable stable release tag.
      def generate_notes(release, source_commit:)
        previous = @history.tag(head: source_commit, below: release.version)
        parameters = { 'tag_name' => Version::Channel.tag(release.version), 'target_commitish' => source_commit }
        parameters['previous_tag_name'] = previous if previous
        response = @api.post('releases/generate-notes', parameters)
        notes = response['body'] if response.is_a?(Hash)
        raise ArgumentError, 'GitHub release notes response has no body' unless notes.is_a?(String)

        notes = ReleasePullRequests.strip(notes)
        raise ArgumentError, "GitHub generated empty release notes for #{Version::Channel.tag(release.version)}" unless meaningful?(notes)

        notes
      end

      # The release notes are recorded in the release state, so no file changes.
      def release!(_release); end

      def next!(_release); end

      # Finds the highest stable release that belongs to the history of the source commit, below the release version.
      # The release's own tag is skipped, so a rerun after the tag was pushed asks for the same range. So is another
      # release that was made from the same commit and pushed only its tag, because no commit is between the two.
      class PreviousRelease
        def tag(head:, below:)
          raise ArgumentError, 'GitHub release notes require full Git history; fetch all commits and tags' if git('rev-parse', '--is-shallow-repository') == 'true'

          limit = Gem::Version.new(below)
          previous_releases(head).select { |release| release.number < limit }.max_by(&:number)&.tag
        end

        private

        def previous_releases(head)
          releases = SourceControl::ReleaseHistory.new { |*arguments| git(*arguments) }.of(head).select(&:stable?)
          releases.reject { |release| release.off_branch? && release.placed == head }
        end

        def git(*)
          output, error, status = Open3.capture3('git', *)
          raise "GitHub release notes Git command failed: #{error.strip}" unless status.success?

          output.strip
        end
      end

      private

      # GitHub always appends a comparison link, even when no pull request was merged.
      def meaningful?(notes)
        notes.gsub(HTML_COMMENT, '').gsub(FULL_CHANGELOG, '').gsub(HEADING, '').match?(/\S/)
      end
    end
  end
end
