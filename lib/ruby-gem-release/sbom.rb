# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'tmpdir'
require_relative 'assets'

module RubyGemRelease
  # The software bill of materials that the project's build writes, attached to the GitHub Release.
  # It joins the release assets, or, without `assets:`, stands in for them with its own retained copy.
  # The release publishes and signs the retained copy, never a later build of the file.
  class Sbom
    # The largest SBOM that `actions/attest` reads.
    LIMIT = 16 * 1024 * 1024
    # Describes the retained copy when there is no asset inventory. It is not published.
    RECORD = 'release-sbom.json'
    SPDX = /\ASPDX-2\.\d+\z/

    # The content is not an SBOM that can be published and signed.
    class InvalidDocument < RuntimeError; end
    private_constant :InvalidDocument

    attr_reader :path

    # The path is relative to the repository. The directory is the release data directory.
    def initialize(path, root: Dir.pwd, directory: nil)
      @path = checked_path(path)
      @root = File.expand_path(root)
      @data_directory = directory unless directory.to_s.empty?
      check_name!
    end

    # Whether the release writes the SBOM itself, instead of the project's build.
    def generated?
      false
    end

    # The name of the release asset.
    def name
      File.basename(@path)
    end

    # Fails unless the project's file is an SBOM that the release can publish and sign.
    def check_source!
      source = File.join(@root, @path)
      check_regular!(source, @path)
      raise "The SBOM #{@path} must stay inside the repository, without symbolic links." unless File.realpath(source) == File.join(File.realpath(@root), @path)

      check_document!(source, @path)
    end

    # The retained SBOM among the published files, checked again.
    def retained(paths)
      path = paths.find { |file| File.basename(file) == name }
      raise "The retained release files do not hold the SBOM #{name}. Remove them to build the release again." unless path

      check_regular!(path, name)
      check_document!(path, name)
      path
    end

    # Retains the SBOM on the current commit, or reuses the copy retained earlier for this release
    # and commit, without reading the project's file again. Returns the retained paths.
    def build!(release, name:, reserved: [])
      raise "The SBOM #{self.name} has the name of a gem that the release publishes." if reserved.include?(self.name)

      identity = { 'name' => name, 'version' => release.version, 'commit' => head }
      File.file?(record_path) ? check_record!(identity) : retain!(identity)
      artifacts(release)
    end

    # The verified retained SBOM.
    def artifacts(release)
      record = read_record
      raise "The retained SBOM belongs to #{record['version']}, not #{release.version}. #{remove_hint}" unless record['version'] == release.version

      check_regular!(retained_path, name)
      raise "The retained SBOM changed: #{name}." unless digest(retained_path) == record['sha256']

      [retained_path]
    end

    private

    def checked_path(path)
      relative = path.delete_prefix('./') if path.is_a?(String)
      return relative.dup.freeze if relative && !relative.start_with?('/', '~') && !relative.match?(/[\x00-\x1f\\]/) && !relative.split('/', -1).intersect?(['', '.', '..', '.git']) && !relative.empty?

      raise ArgumentError, "sbom must be the path of a file inside the repository, not #{path.inspect}."
    end

    def check_name!
      raise ArgumentError, "The sbom file name must use only letters, digits, '.', '_', '+', and '-', starting with a letter or digit, not #{name.inspect}." unless Assets::NAME.match?(name)
      return unless Assets::RESERVED.include?(name) || name.end_with?('.assets.json', '.gem')

      raise ArgumentError, "The sbom file name #{name} is reserved for the release's own files."
    end

    def check_regular!(path, label)
      raise "The SBOM #{label} is missing. #{missing_hint}" unless File.exist?(path) || File.symlink?(path)
      raise "The SBOM #{label} must be a regular file, not a symbolic link or a directory." if File.symlink?(path) || !File.file?(path)
    end

    def missing_hint
      'Write it before the release assets are built.'
    end

    def check_document!(path, label)
      raise "The SBOM #{label} is larger than 16 MiB, the most that can be signed." if File.size(path) > LIMIT

      document = JSON.parse(File.binread(path).force_encoding(Encoding::UTF_8))
      raise InvalidDocument, "The SBOM #{label} must be SPDX 2 JSON with spdxVersion and SPDXID, or CycloneDX JSON with bomFormat, serialNumber, and specVersion." unless spdx?(document) || cyclonedx?(document)
    rescue JSON::ParserError, EncodingError
      raise InvalidDocument, "The SBOM #{label} is not valid JSON."
    end

    def spdx?(document)
      document.is_a?(Hash) && text?(document['spdxVersion']) && SPDX.match?(document['spdxVersion']) && text?(document['SPDXID'])
    end

    def cyclonedx?(document)
      document.is_a?(Hash) && document['bomFormat'] == 'CycloneDX' && text?(document['serialNumber']) && text?(document['specVersion'])
    end

    def text?(value)
      value.is_a?(String) && !value.empty?
    end

    def data_directory
      @data_directory ||= Dir.mktmpdir('ruby-gem-release-')
    end

    def directory
      File.join(data_directory, Assets::DIRECTORY)
    end

    def retained_path
      File.join(directory, name)
    end

    def record_path
      File.join(data_directory, RECORD)
    end

    def remove_hint
      "Remove #{directory} and #{record_path} to retain it again."
    end

    # Copies first and records last, so a failed copy is never reused.
    def retain!(identity)
      check_empty_directory!
      with_source do |source|
        FileUtils.mkdir_p(directory)
        FileUtils.copy_file(source, retained_path)
      end
      File.write(record_path, "#{JSON.generate(identity.merge('sha256' => digest(retained_path)))}\n")
    end

    # Yields the path of the checked SBOM.
    def with_source
      check_source!
      yield File.join(@root, @path)
    end

    def check_empty_directory!
      return unless Dir.exist?(directory) && !Dir.empty?(directory)

      raise "The retained release asset directory #{directory} is not empty and has no SBOM record. Remove it to build the release again."
    end

    def check_record!(identity)
      record = read_record
      return if record.slice(*identity.keys) == identity

      raise "The retained SBOM belongs to #{record.values_at('name', 'version', 'commit').join(' ')}, not #{identity.values.join(' ')}. #{remove_hint}"
    end

    def read_record
      raise "The SBOM #{name} was not retained." unless File.file?(record_path)

      record = JSON.parse(File.read(record_path))
      raise "The record of the retained SBOM is invalid: #{record_path}." unless record?(record)

      record
    rescue JSON::ParserError
      raise "The record of the retained SBOM is invalid: #{record_path}."
    end

    def record?(record)
      record.is_a?(Hash) && record.keys.sort == %w[commit name sha256 version] && record.values.all?(String)
    end

    def head
      output, error, status = Open3.capture3('git', 'rev-parse', 'HEAD', chdir: @root)
      raise "Git command failed: #{error.strip}." unless status.success?

      output.strip
    end

    def digest(path)
      Digest::SHA256.file(path).hexdigest
    end
  end
end
