# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'English'
require 'open3'
require 'tmpdir'

module RubyGemRelease
  # Project-built files attached to the GitHub Release next to the gem. A trusted
  # package command builds them on the release commit; the files that match
  # `files:` are copied unchanged into retained storage with an inventory, and a
  # trusted check command exercises the retained copies.
  class Assets
    DIRECTORY = 'release-assets'
    # The workflow's own recovery files, which an asset must never replace.
    RESERVED = %w[release.gem release.json release.bundle].freeze
    PLACEHOLDERS = %w[{artifact-directory} {release-version} {release-commit}].freeze
    # File names that GitHub keeps unchanged as asset names, so reruns find them again.
    NAME = /\A[A-Za-z0-9][A-Za-z0-9._+-]*\z/

    attr_reader :files, :package_command, :artifact_check_command

    def initialize(files:, artifact_check_command:, package_command: nil, root: Dir.pwd, directory: nil)
      @files = checked_patterns(files)
      @artifact_check_command = checked_command(artifact_check_command, 'artifact_check_command')
      @package_command = package_command.nil? ? nil : checked_command(package_command, 'package_command')
      @root = File.expand_path(root)
      directory ||= ENV.fetch('RELEASE_DATA_DIR', nil)
      @directory = directory unless directory.to_s.empty?
    end

    # Retained storage; the default temporary directory is created only when first used.
    def directory
      File.join(@directory ||= Dir.mktmpdir('ruby-gem-release-'), DIRECTORY)
    end

    # Builds, retains, and checks the assets on the current commit, or reuses and checks
    # assets retained earlier for this release and commit. An SBOM joins the assets. Returns the retained paths.
    def build!(release, name:, reserved: [], sbom: nil)
      commit = head
      if retained?(release)
        verify_inventory!(release, name: name, commit: commit)
      else
        check_reusable_directory!
        run_command(@package_command, release, commit, 'package_command') if @package_command
        retain!(select_files | sbom_files(sbom), { 'name' => name, 'version' => release.version, 'commit' => commit }, reserved, (sbom if sbom&.generated?))
      end
      run_command(@artifact_check_command, release, commit, 'artifact_check_command')
      artifacts(release)
    end

    # The verified retained files and their inventory, in inventory order.
    def artifacts(release)
      path, inventory = read_inventory(release)
      verify_files!(inventory)
      inventory.fetch('assets').map { |asset| File.join(directory, asset.fetch('name')) } + [path]
    end

    def inventory_name(name, version)
      "#{name}-#{version}.assets.json"
    end

    private

    def retained?(release)
      Dir.exist?(directory) && !inventories(release).empty?
    end

    def inventories(release)
      Dir.glob("*-#{release.version}.assets.json", base: directory)
    end

    def check_reusable_directory!
      return unless Dir.exist?(directory) && !Dir.empty?(directory)

      raise "Retained release asset directory #{directory} is not empty and has no inventory; remove it to rebuild the assets"
    end

    # Copies into a private sibling first and renames it into place, so a failed copy leaves nothing to clean up.
    def retain!(selected, identity, reserved, generated)
      check_names!(selected, inventory_name(*identity.values_at('name', 'version')), reserved)
      FileUtils.mkdir_p(File.dirname(directory))
      Dir.mktmpdir("#{DIRECTORY}-", File.dirname(directory)) do |partial|
        write_inventory(partial, identity.merge('assets' => retain_files(selected, partial, generated)))
        replace_directory(partial)
      end
    end

    # The release writes a generated SBOM next to the copies, which can be images that it describes.
    def retain_files(selected, partial, generated)
      records = selected.map { |relative| retain_file(relative, partial) }
      records << record(generated.write!(partial, records.map { |asset| File.join(partial, asset['name']) })) if generated
      records
    end

    def write_inventory(partial, inventory)
      File.write(File.join(partial, inventory_name(inventory['name'], inventory['version'])), "#{JSON.pretty_generate(inventory)}\n")
    end

    # Moves the complete copy into place; an empty placeholder is left for the temporary directory cleanup.
    def replace_directory(partial)
      remove_empty_directory
      File.rename(partial, directory)
      FileUtils.mkdir_p(partial)
    end

    def remove_empty_directory
      Dir.rmdir(directory)
    rescue Errno::ENOENT
      nil
    end

    def retain_file(relative, partial)
      source = File.join(@root, relative)
      destination = File.join(partial, File.basename(relative))
      FileUtils.copy_file(source, destination)
      raise "Release asset changed while it was retained: #{relative}" unless digest(destination) == digest(source)

      record(destination)
    end

    def record(path)
      { 'name' => File.basename(path), 'size' => File.size(path), 'sha256' => digest(path) }
    end

    def select_files
      real_root = File.realpath(@root)
      @files.flat_map do |pattern|
        matches = Dir.glob(pattern, base: @root).sort.reject { |path| path.split('/').include?('.git') }
        files = matches.select { |relative| asset_file?(real_root, relative) }
        raise ArgumentError, "Release asset pattern matches no regular file: #{pattern}" if files.empty?

        files
      end.uniq
    end

    def sbom_files(sbom)
      return [] if sbom.nil? || sbom.generated?

      sbom.check_source!
      [sbom.path]
    end

    def asset_file?(real_root, relative)
      path = File.join(@root, relative)
      return false if File.directory?(path) && !File.symlink?(path)
      raise "Release asset must be a regular file, not a symbolic link: #{relative}" if File.symlink?(path)
      raise "Release asset must be a regular file: #{relative}" unless File.file?(path)
      raise "Release asset must stay inside the repository without symbolic links: #{relative}" unless File.realpath(path) == File.join(real_root, relative)

      true
    end

    def check_names!(selected, inventory, reserved)
      names = selected.map { |relative| File.basename(relative) }
      check_usable!(names)
      duplicates = names.select { |name| names.count(name) > 1 }.uniq
      raise "Release assets must have distinct file names: #{duplicates.join(', ')}" unless duplicates.empty?

      collisions = names & (RESERVED + reserved + [inventory])
      raise "Release assets collide with release file names: #{collisions.join(', ')}" unless collisions.empty?
    end

    def check_usable!(names)
      unusable = names.grep_v(NAME)
      raise "Release asset names must use only letters, digits, '.', '_', '+', and '-', starting with a letter or digit: #{unusable.join(', ')}" unless unusable.empty?
    end

    def read_inventory(release)
      names = inventories(release)
      raise "Expected one retained release asset inventory for #{release.version}, found #{names.size}" unless names.one?

      path = File.join(directory, names.first)
      raise 'Retained release asset inventory must be a regular file' if File.symlink?(path) || !File.file?(path)

      inventory = JSON.parse(File.read(path))
      check_inventory!(inventory, release, names.first)
      [path, inventory]
    end

    def check_inventory!(inventory, release, filename)
      raise 'Retained release asset inventory is invalid' unless inventory.is_a?(Hash) && inventory.keys.sort == %w[assets commit name version]
      raise 'Retained release asset inventory is invalid' unless inventory_identity?(inventory, release, filename) && asset_records?(inventory['assets'], filename)

      names = inventory['assets'].map { |asset| asset['name'] }
      raise 'Retained release asset inventory has duplicate names' unless names.uniq == names
    end

    def inventory_identity?(inventory, release, filename)
      name, version, commit = inventory.values_at('name', 'version', 'commit')
      version == release.version && name.is_a?(String) && filename == inventory_name(name, version) && commit.is_a?(String) && commit.match?(/\A\h{40}(?:\h{24})?\z/)
    end

    def asset_records?(assets, inventory)
      assets.is_a?(Array) && !assets.empty? && assets.all? { |asset| asset_record?(asset, inventory) }
    end

    def asset_record?(asset, inventory)
      return false unless asset.is_a?(Hash) && asset.keys.sort == %w[name sha256 size]

      name, size, sha256 = asset.values_at('name', 'size', 'sha256')
      asset_name?(name, inventory) && size.is_a?(Integer) && sha256.is_a?(String) && sha256.match?(/\A\h{64}\z/)
    end

    def asset_name?(name, inventory)
      name.is_a?(String) && NAME.match?(name) && !(RESERVED + [inventory]).include?(name)
    end

    def verify_inventory!(release, name:, commit:)
      _path, inventory = read_inventory(release)
      raise "Retained release assets belong to #{inventory['name']}, not #{name}" unless inventory['name'] == name
      raise "Retained release assets were built from #{inventory['commit']}, not #{commit}; remove #{directory} to rebuild them" unless inventory['commit'] == commit

      verify_files!(inventory)
    end

    def verify_files!(inventory)
      inventory.fetch('assets').each do |asset|
        name, size, sha256 = asset.values_at('name', 'size', 'sha256')
        path = File.join(directory, name)
        raise "Retained release asset is missing or not a regular file: #{name}" if File.symlink?(path) || !File.file?(path)
        raise "Retained release asset changed: #{name}" unless File.size(path) == size && digest(path) == sha256
      end
    end

    def run_command(command, release, commit, label)
      values = { '{artifact-directory}' => directory, '{release-version}' => release.version, '{release-commit}' => commit }
      arguments = command.map { |argument| argument.gsub(Regexp.union(PLACEHOLDERS), values) }
      environment = { 'RGR_ASSET_DIRECTORY' => directory, 'RGR_RELEASE_VERSION' => release.version, 'RGR_RELEASE_COMMIT' => commit, 'SOURCE_DATE_EPOCH' => source_date_epoch }
      raise "Release asset #{label} could not run: #{arguments.first}" if system(environment, *arguments, chdir: @root).nil?
      raise "Release asset #{label} failed (#{$CHILD_STATUS.exitstatus || $CHILD_STATUS})" unless $CHILD_STATUS.success?

      check_clean!(label)
    end

    def check_clean!(label)
      changes = git('status', '--porcelain=v1', '--untracked-files=all').lines.map(&:chomp)
      return if changes.empty?

      raise "Release asset #{label} changed the working tree; write outputs to ignored paths:\n#{changes.first(20).map { |line| "  #{line}" }.join("\n")}"
    end

    # The captured source commit time, with the same fallback as the gem build.
    def source_date_epoch
      value = ENV.fetch('SOURCE_DATE_EPOCH', '').strip
      value.empty? ? '315619200' : value
    end

    def head
      git('rev-parse', 'HEAD').strip
    end

    def git(*)
      output, error, status = Open3.capture3('git', *, chdir: @root)
      raise "Git command failed: #{error.strip}" unless status.success?

      output
    end

    def digest(path)
      Digest::SHA256.file(path).hexdigest
    end

    def checked_patterns(files)
      raise ArgumentError, 'files must be a nonempty array of repository-relative globs' unless files.is_a?(Array) && !files.empty?

      files.each do |pattern|
        raise ArgumentError, "files must be repository-relative globs without '.', '..', or empty segments: #{pattern.inspect}" unless relative_pattern?(pattern)
      end
      files.dup.freeze
    end

    def relative_pattern?(pattern)
      pattern.is_a?(String) && !pattern.empty? && !pattern.start_with?('/', '~') && !pattern.match?(/[\x00\r\n\\]/) && !pattern.split('/', -1).intersect?(['', '.', '..'])
    end

    def checked_command(command, label)
      valid = command.is_a?(Array) && !command.empty? && command.all? { |argument| argument.is_a?(String) && !argument.include?("\0") } && !command.first.empty?
      raise ArgumentError, "#{label} must be a nonempty array of strings" unless valid

      command.dup.freeze
    end
  end
end
