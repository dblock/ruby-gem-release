# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'
require_relative 'download'
require_relative 'download/zip'
require_relative 'download/github'

module RubyGemRelease
  # Downloads every listed entry into its Git-ignored directory before the gem and
  # assets are built. Every directory is checked before anything is fetched, and
  # files never overwrite each other. A record in the release data directory lets
  # later steps of the same attempt reuse the files instead of downloading again.
  class Downloads
    RECORD = 'release-downloads.json'
    # The workflow's own recovery artifacts, which a download never matches.
    RESERVED_ARTIFACT = /\Arelease-gem-/
    # The largest total of all downloaded files.
    TOTAL_LIMIT = 4 * Download::LIMIT

    attr_reader :entries

    def initialize(entries, fetcher: Download::GitHub.new, root: Dir.pwd, directory: nil, environment: ENV)
      raise ArgumentError, 'download must be a nonempty array of RubyGemRelease::Download entries' unless entries.is_a?(Array) && !entries.empty? && entries.all?(Download)

      @entries = entries.dup.freeze
      @fetcher = fetcher
      @root = File.expand_path(root)
      directory ||= environment.fetch('RELEASE_DATA_DIR', nil)
      @directory = directory unless directory.to_s.empty?
      @attempt = environment.values_at('GITHUB_RUN_ID', 'GITHUB_RUN_ATTEMPT').join('-')
    end

    # Downloads every entry on the current commit, or reuses the files that this attempt already downloaded for it.
    def fetch!(_release = nil)
      commit = git('rev-parse', 'HEAD').strip
      return reuse!(commit) if File.file?(record_path)

      @entries.map(&:into).uniq.each { |into| check_directory!(into) }
      files = @entries.flat_map { |entry| download(entry) }
      write_record(commit, files)
      files.map { |file| file.fetch('path') }
    end

    private

    def record_path
      File.join(@directory ||= Dir.mktmpdir('ruby-gem-release-'), RECORD)
    end

    def write_record(commit, files)
      FileUtils.mkdir_p(File.dirname(record_path))
      File.write(record_path, JSON.generate('commit' => commit, 'attempt' => @attempt, 'files' => files))
    end

    def reuse!(commit)
      record = JSON.parse(File.read(record_path))
      raise "Downloads were made for another commit or attempt; remove #{record_path} and the download directories to download again" unless record.values_at('commit', 'attempt') == [commit, @attempt]

      record.fetch('files').map { |file| unchanged_path(file) }
    end

    def unchanged_path(file)
      relative, sha256 = file.values_at('path', 'sha256')
      path = File.join(@root, relative)
      raise "Downloaded file changed: #{relative}; remove the download directories and #{record_path} to download again" unless File.file?(path) && !File.symlink?(path) && digest(File.binread(path)) == sha256

      relative
    end

    def download(entry)
      directory = File.join(@root, entry.into)
      FileUtils.mkdir_p(directory)
      raise 'Download directories must stay inside the repository' unless File.realpath(directory).start_with?("#{File.realpath(@root)}/")

      send(:"download_#{entry.source}", entry)
    end

    def download_artifact(entry)
      artifacts = @fetcher.artifacts { |name| !RESERVED_ARTIFACT.match?(name) && Download.match?(entry.artifact, name) }
      raise "No artifact of this run matches #{entry.artifact}" if artifacts.empty?

      artifacts.flat_map do |name, bytes|
        files = extract(entry.into, name, bytes)
        puts "Downloaded artifact #{name} into #{entry.into}."
        files
      end
    end

    def download_release(entry)
      assets = @fetcher.release_assets(entry.release) { |name| Download.match?(entry.asset, name) }
      raise "No asset of release #{entry.release} matches #{entry.asset}" if assets.empty?

      assets.map { |name, bytes| write_asset(entry, name, bytes) }
    end

    def write_asset(entry, name, bytes)
      raise "Release asset has an unsafe name: #{name.inspect}" unless Download.filename?(name)

      write_new(entry.into, name, bytes).tap { puts "Downloaded asset #{name} of release #{entry.release} into #{entry.into}." }
    end

    def download_url(entry)
      bytes = @fetcher.url(entry.url)
      raise "Download #{entry.name} has a different SHA-256 than its sha256:" unless digest(bytes) == entry.sha256

      file = write_new(entry.into, entry.name, bytes)
      puts "Downloaded #{entry.name} into #{entry.into}."
      [file]
    end

    def extract(into, artifact, bytes)
      files = []
      Download::Zip.each_entry(bytes, limit: Download::LIMIT) do |zipped|
        relative = safe_entry_name(artifact, zipped.name)
        raise "Artifact #{artifact} contains a file that isn't a regular file: #{zipped.name}" if Download::Zip.special?(zipped)
        next make_directory(into, relative) if zipped.directory

        files << write_new(into, relative, zipped.data)
      end
      files
    rescue ArgumentError => e
      raise "Artifact #{artifact} is not a valid ZIP: #{e.message}"
    end

    def unsafe_part?(part)
      ['', '.', '..'].include?(part) || part.casecmp?('.git')
    end

    def make_directory(into, relative)
      FileUtils.mkdir_p(File.join(@root, into, relative))
    rescue Errno::EEXIST, Errno::ENOTDIR
      raise "Downloads collide at #{File.join(into, relative)}"
    end

    def safe_entry_name(artifact, name)
      parts = name.delete_suffix('/').split('/', -1)
      unsafe = name.start_with?('/') || name.match?(/\\|[[:cntrl:]]|\A[A-Za-z]:/) || parts.empty? || parts.any? { |part| unsafe_part?(part) }
      raise "Artifact #{artifact} has an unsafe file path: #{name.inspect}" if unsafe

      parts.join('/')
    end

    def write_new(into, relative, bytes)
      @total = (@total || 0) + bytes.bytesize
      raise 'Downloads exceed the total download limit' if @total > TOTAL_LIMIT

      path = File.join(@root, into, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::BINARY) { |file| file.write(bytes) }
      { 'path' => File.join(into, relative), 'size' => bytes.bytesize, 'sha256' => digest(bytes) }
    rescue Errno::EEXIST, Errno::ENOTDIR
      raise "Downloads collide at #{File.join(into, relative)}"
    end

    # Checks a directory before anything downloads: inside the repository, not through a file or link, Git-ignored, and empty or absent.
    def check_directory!(into)
      existing = existing_directory(into)
      raise "Download directory #{into} must be ignored by Git, for example under tmp/ or pkg/" unless ignored?(into)
      raise "Download directory #{into} must be empty or absent; remove it to retry a failed download" unless existing.nil? || Dir.empty?(existing)
    end

    # The directory if it exists, or nil; any existing part that isn't a real directory fails.
    def existing_directory(into)
      into.split('/').reduce(@root) do |path, part|
        path = File.join(path, part)
        return nil unless File.exist?(path) || File.symlink?(path)
        raise "Download directory #{into} must not pass through a file or link" if File.symlink?(path) || !File.directory?(path)

        path
      end
    end

    # A file inside the directory matches directory-only patterns such as `/pkg/` before the directory exists.
    def ignored?(into)
      _output, error, status = Open3.capture3('git', 'check-ignore', '--quiet', '--', "#{into}/ruby-gem-release-download", chdir: @root)
      return status.success? if [0, 1].include?(status.exitstatus)

      raise "git check-ignore failed: #{error.strip}"
    end

    def git(*)
      output, error, status = Open3.capture3('git', *, chdir: @root)
      raise "Git command failed: #{error.strip}" unless status.success?

      output
    end

    def digest(bytes)
      Digest::SHA256.hexdigest(bytes)
    end
  end
end
