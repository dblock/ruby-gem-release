# frozen_string_literal: true

require 'open3'
require 'tempfile'
require_relative 'github/existing'
require_relative 'github/pull_requests'
require_relative '../github_api'
require_relative '../version/components'
require_relative '../version/channel'

module RubyGemRelease
  module ReleaseHost
    class GitHub
      # GitHub can take a moment to see a tag that was just pushed; --verify-tag then fails before creating anything.
      UNSEEN_TAG = 'aborting due to --verify-tag flag'
      CREATE_ATTEMPTS = 6
      CREATE_DELAY_SECONDS = 5

      def initialize(repository: nil, latest: nil)
        repository ||= ENV.fetch('GITHUB_REPOSITORY', nil)
        raise ArgumentError, 'repository must be OWNER/REPO' unless repository.nil? || (repository.is_a?(String) && %r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z}.match?(repository))

        @repository = repository
        raise ArgumentError, 'latest must be true, false, :highest, or nil' unless [true, false, :highest, nil].include?(latest)

        @latest = latest
      end

      def publish!(release, package: nil, artifacts: [], assets: nil)
        paths = release_paths(release, package, artifacts)
        asset_paths = asset_paths(release, assets, paths)
        existing = Existing.new(repository: @repository, latest: latest(release))
        missing = [existing.missing(release, paths), existing.missing(release, asset_paths, replace: false)]
        return upload_missing(release, existing, *missing) if existing.exists?

        output, error, status = create_release(release, paths + asset_paths)
        raise "GitHub Release creation failed: #{error.strip}" unless status.success?

        output.strip
      end

      # The pull requests from a branch of the repository, in any state, newest first.
      def pull_requests(branch)
        PullRequests.new(repository: @repository).from(branch)
      end

      def open_pull_request!(branch:, base:, title:, body:)
        PullRequests.new(repository: @repository).open(branch: branch, base: base, title: title, body: body)
      end

      # Removes the channel's GitHub prereleases and their tags beyond the newest keep. It never removes the current
      # build, or the highest build of an unreleased version, which numbers that version's next build. Only releases
      # marked as prereleases whose tags match the channel, and channel tags left without a release, are touched.
      # Drafts stay.
      # Returns the tags it removed.
      def prune_prereleases!(channel:, keep:, current:, api: GitHubAPI.new(repository: @repository))
        releases = api.list('releases')
        builds = channel_builds(releases, channel, api.get('git/matching-refs/tags/v') || [])
        kept = numbering_builds(builds, releases.map { |item| item['tag_name'] }) + builds.first(keep)
        (builds - kept).reject { |build| build[:tag] == current }.filter_map { |build| build[:tag] if removed?(api, build) }
      end

      private

      # The highest build of each version without a stable release, which the next build of that version counts from.
      def numbering_builds(builds, tags)
        builds.group_by { |build| build[:base] }.reject { |base, _| tags.include?("v#{base}") }.values.map(&:first)
      end

      # The channel's published GitHub prereleases, and its tags without a release, such as one left when
      # deleting a tag failed after its release went. Newest first by version, then by number.
      def channel_builds(releases, channel, refs)
        pattern = Version::Channel.tag_pattern(channel)
        builds = releases.filter_map { |item| channel_build(item, pattern) } + orphan_builds(releases, refs, pattern)
        builds.sort_by { |build| [Gem::Version.new(build[:base]), build[:number]] }.reverse
      end

      def orphan_builds(releases, refs, pattern)
        released = releases.to_set { |item| item['tag_name'] }
        tags = refs.map { |ref| ref['ref'].to_s.delete_prefix('refs/tags/') }.reject { |tag| released.include?(tag) }
        tags.filter_map { |tag| channel_build({ 'id' => nil, 'tag_name' => tag, 'prerelease' => true }, pattern) }
      end

      def channel_build(item, pattern)
        match = item['prerelease'] && !item['draft'] && pattern.match(item['tag_name'].to_s)
        { id: item.fetch('id'), tag: item['tag_name'], base: match[1], number: Integer(match[2], 10) } if match
      end

      # Deletes the release first, since an immutable release protects its tag until the release is gone.
      # A tag left behind is found without a release on the next run.
      def removed?(api, build)
        results = [build[:id] && api.delete("releases/#{build[:id]}"), api.delete("git/refs/tags/#{build[:tag]}")]
        results.include?(:deleted)
      end

      def release_paths(release, package, artifacts)
        version = release.version
        raise ArgumentError, 'release version must be MAJOR.MINOR.PATCH or a prerelease' unless version.is_a?(String) && Version::Components::WITH_PRERELEASE.match?(version)
        raise ArgumentError, 'release notes must not be empty' if release.notes && release.notes.strip.empty?

        artifact_paths(package ? package_paths(package, release) : artifacts)
      end

      def package_paths(package, release)
        package.respond_to?(:artifacts) ? package.artifacts(release) : [package.artifact(release)]
      end

      # Project assets are verified retained files; a differing hosted copy is never replaced.
      def asset_paths(release, assets, paths)
        return [] if assets.nil?

        result = artifact_paths(assets.artifacts(release))
        collisions = result.map { |path| File.basename(path) } & paths.map { |path| File.basename(path) }
        raise "Release assets collide with package file names: #{collisions.join(', ')}" unless collisions.empty?

        result
      end

      def upload_missing(release, existing, paths, asset_paths = [])
        edit_release(release) if existing.changed?(release)
        upload(release, paths, clobber: true)
        upload(release, asset_paths, clobber: false)
        existing.url
      end

      def upload(release, paths, clobber:)
        return if paths.empty?

        command = ['gh', 'release', 'upload', Version::Channel.tag(release.version)]
        command << '--clobber' if clobber
        command.push('--repo', @repository) if @repository
        _output, error, status = Open3.capture3(*command, *paths)
        raise "GitHub asset upload failed: #{error.strip}" unless status.success?
      end

      # A prerelease is marked as one and never becomes the latest release.
      def prerelease?(release)
        Version::Components.prerelease?(release.version)
      end

      def latest(release)
        return false if prerelease?(release)

        @latest == :highest ? nil : @latest
      end

      # With latest: :highest, a new release of a lower version leaves the latest release alone; a rerun never changes the flag.
      def latest_when_created(release)
        return latest(release) unless @latest == :highest && !prerelease?(release)

        current = GitHubAPI.new(repository: @repository).get('releases/latest')
        version = current.is_a?(Hash) ? current['tag_name'].to_s.delete_prefix('v') : ''
        false if Version::Components::WITH_PRERELEASE.match?(version) && Gem::Version.new(version) > Gem::Version.new(release.version)
      end

      def create_release(release, paths, attempt: 1)
        arguments = command(release)
        arguments << '--generate-notes' if release.notes.nil?
        result = run_with_notes(arguments, release.notes, paths)
        return result unless attempt < CREATE_ATTEMPTS && result[1].include?(UNSEEN_TAG)

        Kernel.sleep(CREATE_DELAY_SECONDS)
        create_release(release, paths, attempt: attempt + 1)
      end

      def run_with_notes(arguments, notes, paths = [])
        return Open3.capture3(*arguments, *paths) if notes.nil?

        Tempfile.create(['ruby-gem-release-notes-', '.md']) do |file|
          file.write(notes)
          file.close
          Open3.capture3(*arguments, '--notes-file', file.path, *paths)
        end
      end

      def edit_release(release)
        tag = Version::Channel.tag(release.version)
        arguments = ['gh', 'release', 'edit', tag, '--title', tag, '--draft=false', "--prerelease=#{prerelease?(release)}"]
        arguments.push("--latest=#{latest(release)}") unless latest(release).nil?
        arguments.push('--repo', @repository) if @repository
        _output, error, status = run_with_notes(arguments, release.notes)
        raise "GitHub Release update failed: #{error.strip}" unless status.success?
      end

      def command(release)
        tag = Version::Channel.tag(release.version)
        arguments = ['gh', 'release', 'create', tag]
        arguments.push('--repo', @repository) if @repository
        arguments.push('--verify-tag', '--title', tag)
        arguments << '--prerelease' if prerelease?(release)
        latest = latest_when_created(release)
        arguments.push("--latest=#{latest}") unless latest.nil?
        arguments
      end

      def artifact_paths(artifacts)
        raise ArgumentError, 'artifacts must be an array of file paths' unless artifacts.is_a?(Array)

        artifacts.map do |path|
          raise ArgumentError, 'artifact must name an existing file without # or line breaks' unless path.is_a?(String) && !path.match?(/[#\r\n]/) && File.file?(path)

          File.expand_path(path)
        end
      end
    end
  end
end
