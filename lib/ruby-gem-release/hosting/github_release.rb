# frozen_string_literal: true

require 'open3'
require 'tempfile'
require_relative 'github_release/existing'

module RubyGemRelease
  module Hosting
    class GitHubRelease
      def initialize(repository: nil, latest: nil)
        repository ||= ENV.fetch('GITHUB_REPOSITORY', nil)
        raise ArgumentError, 'repository must be OWNER/REPO' unless repository.nil? || (repository.is_a?(String) && %r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z}.match?(repository))

        @repository = repository
        raise ArgumentError, 'latest must be true, false, or nil' unless [true, false, nil].include?(latest)

        @latest = latest
      end

      def publish!(release, package: nil, artifacts: [], assets: nil)
        paths = release_paths(release, package, artifacts)
        asset_paths = asset_paths(release, assets, paths)
        existing = Existing.new(repository: @repository, latest: @latest)
        missing = [existing.missing(release, paths), existing.missing(release, asset_paths, replace: false)]
        return upload_missing(release, existing, *missing) if existing.exists?

        output, error, status = create_release("v#{release.version}", paths + asset_paths, release.notes)
        raise "GitHub Release creation failed: #{error.strip}" unless status.success?

        output.strip
      end

      private

      def release_paths(release, package, artifacts)
        version = release.version
        raise ArgumentError, 'release version must be MAJOR.MINOR.PATCH' unless version.is_a?(String) && /\A(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\z/.match?(version)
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

        command = ['gh', 'release', 'upload', "v#{release.version}"]
        command << '--clobber' if clobber
        command.push('--repo', @repository) if @repository
        _output, error, status = Open3.capture3(*command, *paths)
        raise "GitHub asset upload failed: #{error.strip}" unless status.success?
      end

      def create_release(tag, paths, notes)
        arguments = command(tag)
        arguments << '--generate-notes' if notes.nil?
        run_with_notes(arguments, notes, paths)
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
        tag = "v#{release.version}"
        arguments = ['gh', 'release', 'edit', tag, '--title', tag, '--draft=false', '--prerelease=false']
        arguments.push("--latest=#{@latest}") unless @latest.nil?
        arguments.push('--repo', @repository) if @repository
        _output, error, status = run_with_notes(arguments, release.notes)
        raise "GitHub Release update failed: #{error.strip}" unless status.success?
      end

      def command(tag)
        arguments = ['gh', 'release', 'create', tag]
        arguments.push('--repo', @repository) if @repository
        arguments.push('--verify-tag', '--title', tag)
        arguments.push("--latest=#{@latest}") unless @latest.nil?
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
