# frozen_string_literal: true

require_relative '../version/components'

module RubyGemRelease
  module SourceControl
    # The tagged releases of a repository, and which of them belong to a branch. A release belongs to a branch
    # when the history of the branch has the tagged commit. A release that pushed only its tag leaves its
    # commit off the branch, so it belongs when the history has the commit that it was made from.
    class ReleaseHistory
      TRAILER = 'Branch-Updates'
      PULL_REQUEST = 'pull-request'
      # The values of the trailer that say the release commit was made off the branch.
      OFF_BRANCH = [PULL_REQUEST, 'none'].freeze
      FORMAT = "--format=%H%x09%P%x09%(trailers:key=#{TRAILER},valueonly,separator=%x2C)%x09%s".freeze
      private_constant :FORMAT

      # A release commit and the commit it was made from, which are the same when the release changed no file.
      # The placed commit is the one that is on the branch, and updates is the value of the trailer.
      Release = Data.define(:version, :commit, :source, :placed, :updates) do
        def tag
          "v#{version}"
        end

        def made_from?(other)
          [commit, source].include?(other)
        end

        def off_branch?
          placed != commit
        end

        def number
          Gem::Version.new(version)
        end

        def stable?
          !Version::Components.prerelease?(version)
        end
      end

      def self.message(subject, branch_updates)
        value = branch_updates.to_s.tr('_', '-')
        OFF_BRANCH.include?(value) ? "#{subject}\n\n#{TRAILER}: #{value}" : subject
      end

      # The block runs a Git command and returns its output.
      def initialize(&command)
        @command = command
      end

      # The releases that belong to the history of a commit. A prerelease channel build has another form of tag, and never belongs.
      def of(commit)
        merged = run('tag', '--merged', commit, '--list', 'v*').lines(chomp: true).to_set
        history = nil
        all.select do |release|
          next true if merged.include?(release.tag)
          next false unless release.off_branch?

          history ||= run('rev-list', commit).lines(chomp: true).to_set
          history.include?(release.placed)
        end
      end

      # The releases made from a commit, wherever their release commits are.
      def from(commit)
        all.select { |release| release.made_from?(commit) }
      end

      private

      def all
        commits = release_commits
        tags = run('for-each-ref', '--format=%(refname:strip=2) %(objectname) %(*objectname)', 'refs/tags/v*').lines.map(&:split)
        tags.filter_map do |name, object, peeled|
          version = name.delete_prefix('v')
          found = commits[peeled || object]
          release(version, peeled || object, *found) if found && Version::Components::WITH_PRERELEASE.match?(version)
        end
      end

      def release(version, commit, parent, updates, subject)
        source = parent && subject == "Prepare release #{version}" ? parent : commit
        Release.new(version: version, commit: commit, source: source, placed: OFF_BRANCH.include?(updates) ? source : commit, updates: updates)
      end

      # The first parent, trailer and subject of each tagged commit.
      def release_commits
        run('log', '--no-walk', '--tags=v*', FORMAT, '--').lines(chomp: true).to_h do |line|
          commit, parents, updates, subject = line.split("\t", 4)
          [commit, [parents.split.first, updates, subject]]
        end
      end

      # Tags and subjects of other commits can have any bytes, whatever the locale is.
      def run(*)
        @command.call(*).dup.force_encoding(Encoding::UTF_8).scrub
      end
    end
  end
end
