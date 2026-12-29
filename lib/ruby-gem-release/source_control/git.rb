# frozen_string_literal: true

require 'open3'
require 'tmpdir'
require 'fileutils'
require_relative 'git/floating_tags'
require_relative 'git/preparation'
require_relative 'git/pull_request'
require_relative 'git/release_commit'
require_relative 'git/source_commit'
require_relative 'git/tag_only'
require_relative 'release_history'
require_relative '../version/components'
require_relative '../version/channel'

module RubyGemRelease
  module SourceControl
    class Git
      include FloatingTags
      include TagOnly
      include PullRequest
      include SourceCommit
      include ReleaseCommit

      # What a release does to its branch: push its commits, open a pull request with them, or nothing.
      BRANCH_UPDATES = %i[push pull_request none].freeze
      BRANCH_UPDATES_MESSAGE = 'branch_updates must be :push, :pull_request, or :none'

      attr_reader :branch_updates, :tag_updates

      # Release notes as a tag keeps them: without surrounding blank space and with Unix line endings.
      def self.normalized_notes(notes)
        notes.gsub("\r\n", "\n").strip
      end

      def self.command(*)
        output, error, status = Open3.capture3('git', *)
        raise "Git command failed: #{error.strip}\n#{output.strip}" unless status.success?

        output
      end

      def initialize(branch: nil, remote: 'origin', directory: nil, branch_updates: :push, tag_updates: :commit)
        raise ArgumentError, BRANCH_UPDATES_MESSAGE unless BRANCH_UPDATES.include?(branch_updates)

        SourceCommit.check!(tag_updates, branch_updates)
        @tag_updates = tag_updates

        @branch_updates = branch_updates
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
        fetch_tags
        raise advanced unless remote_head == expected || (allow_ancestor && ancestor?(expected, remote_head))
      end

      def check_clean!
        preparation.check_clean!
      end

      def stage_changes!(&)
        preparation.stage_changes!(&)
      end

      # Like stage_changes!, for the edits of a release: a failure puts them back.
      def stage_release!(&)
        preparation.stage_release!(&)
      end

      def restore_release!
        preparation.restore_release!
      end

      def commit!(release)
        @release = release
        @next_commit_parent = nil
        @source_commit = ENV['SOURCE_COMMIT'] || head
        # A release commit that is never pushed to a branch must not move the checked-out one.
        run('switch', '--quiet', '--detach') if pushes_only_tag?
        check_source!(release)
        @last_commit = source_commit? ? commit_nothing! : commit_release(release)
      end

      def commit_next!(release)
        raise ArgumentError, 'next development iteration version is required' if release.next_version.to_s.empty?

        @release = release
        check_release_commit!(release)
        repeated = next_commit?(release)
        @next_commit_parent = repeated ? tag_commit(release.version) : head
        existing = repeated ? iteration(head) : next_iteration(release)
        @last_commit = existing ? reuse_iteration!(existing, release) : commit_iteration(release)
      end

      # With notes, the tag is annotated and its message keeps the notes after a `Release X.Y.Z.` subject, so reruns reuse them.
      def tag!(release, notes: nil)
        @release = release
        check_release_commit!(release) if @last_commit
        ensure_clean!
        fetch!
        existing = tag_commit(release.version)
        raise "Release tag already exists at another commit: #{tag_name(release.version)}" if existing && existing != head

        check_publishable!(release, existing)
        existing ? check_tag_notes!(release.version, notes) : create_tag(release.version, notes)
        write_bundle(release)
      end

      # The release notes kept in the message of an annotated release tag, without any signature,
      # or nil when there is no such tag or message.
      def release_notes(version)
        ref = "refs/tags/#{tag_name(version)}"
        return unless tag_commit(version) && tag_field(ref, 'objecttype') == 'tag' && tag_field(ref, 'contents:subject') == tag_subject(version)

        notes = tag_field(ref, 'contents:body')
        notes unless notes.empty?
      end

      def push!(release = @release)
        raise ArgumentError, 'a release context is required before pushing' unless release

        check_release_commit!(release)
        check_tag!(release)
        fetch!
        return push_prerelease_tag!(release) if channel
        return push_release_tag!(release) if off_branch?

        @next_commit_parent ? push_iteration! : push_release!(release)
      end

      # A run that pushes only a tag fetched the tags at capture; later, a tag another run pushed must not clobber
      # the local one, so the push can report it.
      def fetch!
        pushes_only_tag? ? run('fetch', @remote, branch) : fetch_tags
      end

      def tag_commit(version)
        ref = "refs/tags/#{tag_name(version)}"
        _output, error, status = Open3.capture3('git', 'show-ref', '--verify', '--quiet', ref)
        return if status.exitstatus == 1
        raise "Cannot inspect release tag: #{error}" unless status.success?

        run('rev-parse', "#{ref}^{commit}").strip
      end

      # The tags matching a pattern, such as v1.2.0-next.*, with the commit each points at.
      def tag_commits(pattern)
        run('for-each-ref', '--format=%(refname:strip=2) %(objectname) %(*objectname)', "refs/tags/#{pattern}").lines.to_h do |line|
          name, object, peeled = line.split
          [name, peeled || object]
        end
      end

      # The tags matching a pattern that were released from a commit, with the current `tag_updates` setting.
      def tags_from(commit, pattern)
        near = run('log', '--no-walk', "--tags=#{pattern}", '--format=%H %P', '--').lines.map(&:split).select { |found, parent| [found, parent].include?(commit) }.to_set(&:first)
        tag_commits(pattern).select { |tag, tagged| near.include?(tagged) && released_as_set?(tag, tagged, commit) }.keys
      end

      # The tags matching a pattern whose history has a commit.
      def tags_with(commit, pattern)
        run('tag', '--contains', commit, '--list', pattern).lines(chomp: true)
      end

      # The commit that a tag was released from: the parent of its release commit, or the tagged commit itself.
      # A person can give a source commit the title of a stable release commit, but not the trailer.
      def released_from(tag)
        commit, parents, updates, subject = run('log', '-1', ReleaseHistory::FORMAT, "refs/tags/#{tag}", '--').b.chomp.split("\t", 4)
        version = subject.to_s[/\APrepare release (\S+)\z/, 1]
        made = version && tag_name(version) == tag && (Version::Components.prerelease?(version) || !updates.empty?)
        made ? parents.split.first : commit
      end

      # The highest stable release that belongs to the remote branch, or nil. below: leaves out that version and higher ones.
      def highest_stable_release(below: nil)
        releases = release_history.of(fetched_head).select(&:stable?)
        releases = releases.select { |release| release.number < Gem::Version.new(below) } if below
        releases.max_by(&:number)
      end

      # Raises unless version is higher than every release that belongs to the history of the checkout, so a
      # maintenance branch can release an older line. A tag at the checked-out commit, or on its release
      # commit, is a rerun. The branch may move on during a release that pushes only a tag, so such a release is
      # compared with the releases of the remote branch. A channel build passes its own version as build:, and the
      # stable version it previews is compared with the stable releases. In a tag-only workflow, that version already
      # follows the releases, so a release made since then does not stop the build.
      def check_newer_version!(version, build: nil)
        return if rerun?(build || version)
        return check_newer_build!(version) if build

        check_free_version!(version)
        history = off_branch? ? fetched_head : 'HEAD'
        check_higher!(version, highest_release(history))
      end

      # Checks a channel release before anything is published: its tag is free or already at this build,
      # and its stable version is not released, unless the workflow is tag-only. Returns :pushed when the tag is already at this build.
      def check_prerelease_tag!(release)
        base = previewed_version(release)
        tag = tag_name(release.version)
        existing = remote_tag(release.version)
        return :pushed if existing == head
        raise "Prerelease tag #{tag} already exists at another commit; another run took this number, so start a new run" if existing
        raise "Version #{base} was released meanwhile as v#{base}, so the #{tag} prerelease is stale and was not published" if !tag_only? && remote_tag(base)

        :new
      end

      # Whether commit includes other in its history.
      def contains?(commit, other)
        ancestor?(other, commit)
      end

      def parents(commit)
        run('rev-list', '--parents', '-n', '1', commit).split.drop(1)
      end

      def next_iteration(release)
        fetch!
        candidate = existing_iteration(release)
        iteration(candidate) if candidate
      end

      # The branch that the release runs from.
      def branch
        @branch ||= run('symbolic-ref', "refs/remotes/#{@remote}/HEAD").strip.delete_prefix("refs/remotes/#{@remote}/")
      end

      def write_bundle(release)
        FileUtils.mkdir_p(directory)
        run('bundle', 'create', File.join(directory, 'release.bundle'), 'HEAD', "refs/tags/#{tag_name(release.version)}")
      end

      private

      def tag_subject(version)
        "Release #{version}."
      end

      def tag_field(ref, field)
        run('for-each-ref', "--format=%(#{field})", ref).strip
      end

      def create_tag(version, notes)
        return run('tag', tag_name(version)) if notes.nil?
        raise ArgumentError, 'release notes for the tag must be a nonempty string' unless notes.is_a?(String) && notes.match?(/\S/)

        Dir.mktmpdir('ruby-gem-release-tag-') do |temporary|
          path = File.join(temporary, 'message')
          File.binwrite(path, "#{tag_subject(version)}\n\n#{self.class.normalized_notes(notes)}\n")
          run('tag', '--annotate', '--cleanup=verbatim', '--file', path, tag_name(version))
        end
      end

      def check_tag_notes!(version, notes)
        tagged = release_notes(version)
        return if tagged.nil? && notes.nil?
        raise "Release tag #{tag_name(version)} keeps release notes, but this release has none to keep" if notes.nil?
        raise "Release tag #{tag_name(version)} keeps no release notes" if tagged.nil?
        raise "Release tag #{tag_name(version)} keeps different release notes" unless tagged == self.class.normalized_notes(notes)
      end

      def check_free_version!(version)
        check_free_tag!(version)
        check_free_release_branch!(version)
      end

      def fetched_head
        fetch!
        remote_head
      end

      # Before anything is published, a release that pushes only its tag also checks that no other run took its tag.
      def check_publishable!(release, existing)
        raise advanced unless release_current?(existing)

        check_release_tag!(release) if off_branch? && channel.nil?
      end

      # The version of a tag-only build follows the releases already.
      def check_newer_build!(version)
        check_higher!(version, highest_stable_release&.version) unless tag_only?
      end

      def check_higher!(version, highest)
        return if highest.nil? || Gem::Version.new(version) > Gem::Version.new(highest)

        raise ArgumentError, "version #{version} is not higher than #{highest}, which this branch already released as v#{highest}"
      end

      def highest_release(history)
        release_history.of(history).max_by(&:number)&.version
      end

      # The stable version that a channel build comes before.
      def previewed_version(release)
        base, = Version::Channel.parse(release.version, channel)
        base || raise(ArgumentError, "version #{release.version} is not a #{channel} prerelease version")
      end

      def release_history
        ReleaseHistory.new(&method(:run))
      end

      def rerun?(version)
        existing = tag_commit(version)
        return existing == head if source_commit?

        !existing.nil? && run('rev-list', '--parents', '--max-count=1', existing).split.include?(head)
      end

      def reuse_release!(existing)
        preparation.verify!
        raise 'Existing release tag differs from the intended tree; tag_updates may have changed since the first run' unless run('write-tree').strip == run('rev-parse', "#{existing}^{tree}").strip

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

      # A release that pushes only a tag builds on a commit of the branch, which may have moved on since.
      def release_current?(existing)
        expected = @source_commit || ENV.fetch('SOURCE_COMMIT')
        return ancestor?(expected, remote_head) if pushes_only_tag?

        remote_head == expected || (existing && ancestor?(head, remote_head))
      end

      def commit_iteration(release)
        commit_changes(next_message(release), required: true)
      end

      def push_iteration!
        return if ancestor?(head, remote_head)

        check_current!(expected: @next_commit_parent)
        run('push', @remote, "HEAD:refs/heads/#{branch}")
      end

      def push_release!(release)
        return push_missing_tag(release) if ancestor?(head, remote_head)

        check_current!(expected: @source_commit || ENV.fetch('SOURCE_COMMIT'))
        run('push', '--atomic', @remote, "HEAD:refs/heads/#{branch}", "refs/tags/#{tag_name(release.version)}")
      end

      def iteration(candidate)
        version = run('log', '-1', '--format=%s', candidate)[/\APrepare next development iteration, (\d+\.\d+\.\d+(?:\.#{Version::Components::PRERELEASE.source})?)\n?\z/, 1]
        { commit: candidate, version: version, tree: run('rev-parse', "#{candidate}^{tree}").strip } if version
      end

      # A pull request keeps the next development iteration on its own branch.
      def existing_iteration(release)
        return iteration_on_release_branch(release) if pull_request?

        released = tag_commit(release.version)
        iteration_after(released) if released && ancestor?(released, remote_head)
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
        ref = "refs/tags/#{tag_name(version)}"
        output = run('ls-remote', '--tags', @remote, ref, "#{ref}^{}")
        entries = output.lines.map(&:split).to_h { |sha, name| [name, sha] }
        entries["#{ref}^{}"] || entries[ref]
      end

      # Pushes only the tag of a channel release, at the commit made for its build, never the branch.
      # The number is taken when the tag is pushed, so a tag that another run pushed first fails the release.
      def push_prerelease_tag!(release)
        return if check_prerelease_tag!(release) == :pushed
        raise advanced unless release_current?(nil)

        push_new_tag(tag_name(release.version))
      end

      def push_new_tag(tag)
        run('push', @remote, "refs/tags/#{tag}")
      rescue RuntimeError => e
        raise "Pushing prerelease tag #{tag} was rejected; if another run created it meanwhile, start a new run. #{e.message}"
      end

      def push_missing_tag(release)
        existing = remote_tag(release.version)
        raise 'Remote release tag points at another commit' if existing && existing != head

        run('push', @remote, "refs/tags/#{tag_name(release.version)}") unless existing
      end

      def tag_name(version)
        Version::Channel.tag(version)
      end

      def channel
        Version::Channel.current
      end

      def advanced
        return "The source commit is no longer on #{branch}; start a new prerelease" if channel
        return "The source commit of a release that pushes only its tag must be on the remote branch #{branch}" if off_branch?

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
