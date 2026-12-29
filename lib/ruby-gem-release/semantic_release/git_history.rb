# frozen_string_literal: true

require 'open3'
require_relative 'decision'
require_relative '../source_control/release_history'

module RubyGemRelease
  class SemanticRelease
    class GitHistory
      # The commits that a release makes, and the merge of its pull request, by any merge method. None of them is a change to release.
      RELEASE_SUBJECTS = [
        /\A(?:Release|Prepare release|Prepare next development iteration,) (?<version>\S+)(?: \(#\d+\))?\z/,
        %r{\AMerge pull request #\d+ from [^/\s]+/release/v(?<version>\S+)\z}
      ].freeze

      # With tag_only:, the release pushes only its tag, so a release tag on head itself is of this run or another run from the same commit.
      def read(head:, tag_only: false)
        check_head!(head)
        last_release = last_release(head, tag_only)
        range = last_release ? "#{last_release.fetch('commit')}..#{head}" : head
        entries = run('log', '--reverse', '-z', '--format=%H%x00%B', range, '--').split("\0")
        commits = entries.each_slice(2).map { |sha, message| { 'sha' => sha, 'message' => message } }
        { last_release: last_release, commits: commits.reject { |commit| release_commit?(commit.fetch('message')) } }
      end

      private

      def release_commit?(message)
        subject = message.lines.first.to_s.strip
        version = RELEASE_SUBJECTS.filter_map { |pattern| subject[pattern, :version] }.first
        !version.nil? && Version::Components::WITH_PRERELEASE.match?(version)
      end

      def check_head!(head)
        raise ArgumentError, 'semantic history requires the captured commit SHA' unless head.is_a?(String) && Decision::SHA.match?(head)
        raise ArgumentError, 'semantic releases require a complete checkout; fetch full history and tags' if run('rev-parse', '--is-shallow-repository').strip == 'true'
        raise ArgumentError, 'checkout changed before semantic analysis' unless run('rev-parse', 'HEAD').strip == head
      end

      # A release made from head has none of the commits to analyze behind it, so the one before it is the last release.
      def last_release(head, tag_only)
        releases = SourceControl::ReleaseHistory.new { |*arguments| run(*arguments) }.of(head).select(&:stable?)
        releases.reject! { |release| release.placed == head && (tag_only || release.off_branch?) }
        release = releases.max_by(&:number)
        { 'tag' => release.tag, 'version' => release.version, 'commit' => release.commit } if release
      end

      def run(*)
        output, error, status = Open3.capture3('git', *)
        raise "Semantic history Git command failed: #{error.strip}" unless status.success?

        output
      end
    end
  end
end
