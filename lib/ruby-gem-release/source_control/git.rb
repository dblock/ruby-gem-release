# frozen_string_literal: true

require 'open3'
require 'tmpdir'
require 'fileutils'
require_relative 'git/preparation'
require_relative '../version/components'

module RubyGemRelease
  module SourceControl
    class Git
      # Release notes as a tag keeps them: without surrounding blank space and with Unix line endings.
      def self.normalized_notes(notes)
        notes.gsub("\r\n", "\n").strip
      end

      def self.command(*)
        output, error, status = Open3.capture3('git', *)
        raise "Git command failed: #{error.strip}\n#{output.strip}" unless status.success?

        output
      end

      def initialize(branch: nil, remote: 'origin', directory: nil)
        @remote = remote
        @branch = branch || ENV.fetch('DEFAULT_BRANCH', nil)
        directory ||= ENV.fetch('RELEASE_DATA_DIR', nil)
        @directory = directory unless directory.to_s.empty?
      end

      def configure!(name: 'ruby-gem-release', email: 'ruby-gem-release@localhost')
        [name, email].each do |value|
          raise ArgumentError, 'Git identity must be nonempty and contain no line breaks' unless value.is_a?(String) && !value.strip.empty? && !value.match?(/[\r\n]/)
        end
        run('config', '--local', 'user.name', name)
        run('config', '--local', 'user.email', email)
      end

      def head
        run('rev-parse', 'HEAD').strip
      end

      def timestamp(commit)
        run('show', '-s', '--format=%ct', commit).strip
      end

      def check_current!(expected: head, allow_ancestor: false)
        run('fetch', @remote, branch, '--tags')
        raise advanced unless remote_head == expected || (allow_ancestor && ancestor?(expected, remote_head))
      end

      def check_clean!
        preparation.check_clean!
      end

      def stage_changes!(&)
        preparation.stage_changes!(&)
      end

      def commit!(release)
        @release = release
        @next_commit_parent = nil
        @source_commit = ENV['SOURCE_COMMIT'] || head
        existing = tag_commit(release.version)
        return reuse_release!(existing) if existing

        commit_changes("Prepare release #{release.version}", required: false)
      end

      def commit_next!(release)
        raise ArgumentError, 'next development iteration version is required' if release.next_version.to_s.empty?

        @release = release
        @next_commit_parent = head
        existing = next_iteration(release)
        return reuse_iteration!(existing, release) if existing

        commit_changes("Prepare next development iteration, #{release.next_version}", required: true)
      end

      # With notes, the tag is annotated and its message keeps the notes after a `Release X.Y.Z.` subject, so reruns reuse them.
      def tag!(release, notes: nil)
        @release = release
        ensure_clean!
        fetch!
        existing = tag_commit(release.version)
        raise "Release tag already exists at another commit: v#{release.version}" if existing && existing != head

        raise advanced unless release_current?(existing)

        existing ? check_tag_notes!(release.version, notes) : create_tag(release.version, notes)
        write_bundle(release)
      end

      # The release notes kept in the message of an annotated release tag, without any signature,
      # or nil when there is no such tag or message.
      def release_notes(version)
        ref = "refs/tags/v#{version}"
        return unless tag_commit(version) && tag_field(ref, 'objecttype') == 'tag' && tag_field(ref, 'contents:subject') == tag_subject(version)

        notes = tag_field(ref, 'contents:body')
        notes unless notes.empty?
      end

      def push!(release = @release)
        raise ArgumentError, 'a release context is required before pushing' unless release

        fetch!
        @next_commit_parent ? push_iteration! : push_release!(release)
      end

      def fetch!
        run('fetch', @remote, branch, '--tags')
      end

      def tag_commit(version)
        ref = "refs/tags/v#{version}"
        _output, error, status = Open3.capture3('git', 'show-ref', '--verify', '--quiet', ref)
        return if status.exitstatus == 1
        raise "Cannot inspect release tag: #{error}" unless status.success?

        run('rev-parse', "#{ref}^{commit}").strip
      end

      def next_iteration(release)
        fetch!
        released = tag_commit(release.version)
        return unless released && ancestor?(released, remote_head)

        candidate = iteration_after(released)
        return unless candidate

        version = run('log', '-1', '--format=%s', candidate)[/\APrepare next development iteration, (\d+\.\d+\.\d+(?:\.#{Version::Components::PRERELEASE.source})?)\n?\z/, 1]
        { commit: candidate, version: version, tree: run('rev-parse', "#{candidate}^{tree}").strip } if version
      end

      def write_bundle(release)
        FileUtils.mkdir_p(directory)
        run('bundle', 'create', File.join(directory, 'release.bundle'), 'HEAD', "refs/tags/v#{release.version}")
      end

      private

      def tag_subject(version)
        "Release #{version}."
      end

      def tag_field(ref, field)
        run('for-each-ref', "--format=%(#{field})", ref).strip
      end

      def create_tag(version, notes)
        return run('tag', "v#{version}") if notes.nil?
        raise ArgumentError, 'release notes for the tag must be a nonempty string' unless notes.is_a?(String) && notes.match?(/\S/)

        Dir.mktmpdir('ruby-gem-release-tag-') do |temporary|
          path = File.join(temporary, 'message')
          File.binwrite(path, "#{tag_subject(version)}\n\n#{self.class.normalized_notes(notes)}\n")
          run('tag', '--annotate', '--cleanup=verbatim', '--file', path, "v#{version}")
        end
      end

      def check_tag_notes!(version, notes)
        tagged = release_notes(version)
        return if tagged.nil? && notes.nil?
        raise "Release tag v#{version} keeps release notes, but this release has none to keep" if notes.nil?
        raise "Release tag v#{version} keeps no release notes" if tagged.nil?
        raise "Release tag v#{version} keeps different release notes" unless tagged == self.class.normalized_notes(notes)
      end

      def reuse_release!(existing)
        preparation.verify!
        raise 'Existing release tag differs from the intended tree' unless run('write-tree').strip == run('rev-parse', "#{existing}^{tree}").strip

        run('update-ref', 'HEAD', existing, head)
        preparation.clear!
        head
      end

      def reuse_iteration!(existing, release)
        preparation.verify!
        raise 'Existing development iteration differs from the intended changes' unless existing.fetch(:version) == release.next_version && existing.fetch(:tree) == run('write-tree').strip

        run('update-ref', 'HEAD', existing.fetch(:commit), head)
        preparation.clear!
        head
      end

      def release_current?(existing)
        expected = @source_commit || ENV.fetch('SOURCE_COMMIT')
        remote_head == expected || (existing && ancestor?(head, remote_head))
      end

      def push_iteration!
        return if ancestor?(head, remote_head)

        check_current!(expected: @next_commit_parent)
        run('push', @remote, "HEAD:refs/heads/#{branch}")
      end

      def push_release!(release)
        return push_missing_tag(release) if ancestor?(head, remote_head)

        check_current!(expected: @source_commit || ENV.fetch('SOURCE_COMMIT'))
        run('push', '--atomic', @remote, "HEAD:refs/heads/#{branch}", "refs/tags/v#{release.version}")
      end

      def iteration_after(released)
        candidate = run('rev-list', '--first-parent', '--reverse', "#{released}..#{remote_head}").lines.first&.strip
        candidate if candidate && run('rev-list', '--parents', '-n', '1', candidate).split == [candidate, released]
      end

      def ancestor?(commit, descendant)
        _output, error, status = Open3.capture3('git', 'merge-base', '--is-ancestor', commit, descendant)
        raise "Cannot inspect Git ancestry: #{error}" unless [0, 1].include?(status.exitstatus)

        status.success?
      end

      def remote_tag(version)
        output = run('ls-remote', '--tags', @remote, "refs/tags/v#{version}", "refs/tags/v#{version}^{}")
        entries = output.lines.map(&:split).to_h { |sha, ref| [ref, sha] }
        entries["refs/tags/v#{version}^{}"] || entries["refs/tags/v#{version}"]
      end

      def push_missing_tag(release)
        existing = remote_tag(release.version)
        raise 'Remote release tag points at another commit' if existing && existing != head

        run('push', @remote, "refs/tags/v#{release.version}") unless existing
      end

      def branch
        @branch ||= run('symbolic-ref', "refs/remotes/#{@remote}/HEAD").strip.delete_prefix("refs/remotes/#{@remote}/")
      end

      def advanced
        default = ENV.fetch('DEFAULT_BRANCH', nil)
        "#{default.nil? || branch == default ? 'Default branch' : "Branch #{branch}"} advanced; start a new release"
      end

      def remote_head
        run('rev-parse', "refs/remotes/#{@remote}/#{branch}").strip
      end

      def ensure_clean!
        raise 'Gem build changed the working tree after the release commit' unless run('status', '--porcelain', '--untracked-files=all').empty?
      end

      def commit_changes(message, required:)
        preparation.verify!
        output = run('diff', '--cached', '--name-only', '-z')
        raise 'Preparing the next development iteration did not change any files' if required && output.empty?

        if output.empty?
          preparation.clear!
          return head
        end

        run('commit', '-m', message)
        preparation.clear!
        head
      end

      def preparation
        @preparation ||= Preparation.new(directory: directory, &method(:run))
      end

      # Creates the default temporary directory only when release data is first written or read.
      def directory
        @directory ||= Dir.mktmpdir('ruby-gem-release-git-')
      end

      def run(*)
        self.class.command(*)
      end
    end
  end
end
