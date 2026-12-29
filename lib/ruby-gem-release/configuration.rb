# frozen_string_literal: true

require 'json'
require_relative 'workflow/semantic_ruby_gem'

module RubyGemRelease
  # The release settings of `rgr.json`, which stand in for keywords of the standard workflows.
  # Keywords given to `workflow` win over the file, so Ruby objects cover what JSON cannot.
  class Configuration
    PATH = 'rgr.json'
    WORKFLOWS = { 'numeric' => Workflow::RubyGem, 'semantic' => Workflow::SemanticRubyGem }.freeze
    DESTINATIONS = %w[rubygems github].freeze
    CHANGELOGS = { 'keep-a-changelog' => :KeepAChangelog, 'intridea' => :Intridea, 'github-release-notes' => :GitHubReleaseNotes }.freeze
    FORMATS = ['automatic', 'disabled', *CHANGELOGS.keys].freeze
    # The headings, pending or released, that tell the changelog formats apart.
    HEADINGS = {
      'keep-a-changelog' => /^\#{1,6} \[(Unreleased\]|[^\]\n]+\] - \d{4}-\d{2}-\d{2})/,
      'intridea' => %r{^\#{1,6} \S+ \((Next|\d{4}/\d{1,2}/\d{1,2})\)}
    }.freeze
    # Each workflow keyword and the settings that make it, in the order they are built.
    KEYWORDS = {
      version: %w[version-file version-constant], changelog: %w[changelog changelog-format placeholder], next_version: %w[next-version],
      destinations: %w[destinations], channels: %w[channels], branches: %w[branches], floating_tags: %w[floating-tags],
      version_references: %w[version-references], release_references: %w[release-references],
      sbom: %w[sbom], branch_updates: %w[branch-updates], tag_updates: %w[tag-updates]
    }.freeze
    BRANCH_UPDATES = %w[push pull-request none].freeze
    TAG_UPDATES = %w[commit none].freeze
    SETTINGS = ['workflow', *KEYWORDS.values.flatten].freeze
    STRINGS = %w[workflow version-file version-constant changelog changelog-format placeholder].freeze

    def initialize(path = nil)
      @path = path || PATH
      @settings = path.nil? && !File.exist?(PATH) ? {} : read
    end

    # The configured workflow, ready for `install_tasks`. A keyword given here replaces its settings.
    def workflow(**overrides)
      type = WORKFLOWS.fetch(@settings.fetch('workflow', 'numeric')) { invalid!("workflow must be #{choices(WORKFLOWS.keys)}") }
      @semantic = type == Workflow::SemanticRubyGem
      type.new(**keywords(type, overrides), **overrides)
    end

    private

    def read
      settings = JSON.parse(File.read(@path))
      invalid!('the file must hold a JSON object') unless settings.is_a?(Hash)

      check_settings!(settings)
    rescue SystemCallError
      invalid!(File.exist?(@path) ? 'the file cannot be read' : 'the file does not exist')
    rescue JSON::ParserError => e
      invalid!("the file is not valid JSON: #{e.message.lines.first.strip}")
    end

    def check_settings!(settings)
      unknown = settings.keys - SETTINGS
      invalid!("unknown settings #{unknown.join(', ')}") unless unknown.empty?

      wrong = STRINGS.find { |name| settings.key?(name) && !(settings[name].is_a?(String) && !settings[name].empty?) }
      invalid!("#{wrong} must be a nonempty string") if wrong

      settings
    end

    def invalid!(message)
      raise ArgumentError, "#{@path}: #{message.delete_suffix('.')}."
    end

    def choices(values)
      values.map(&:inspect).join(' or ')
    end

    # The version and, for numeric releases, the changelog have no workflow default, so they are always built.
    def keywords(type, overrides)
      required = type == Workflow::RubyGem ? %i[version changelog] : %i[version]
      wanted = KEYWORDS.select { |keyword, names| !overrides.key?(keyword) && (required.include?(keyword) || names.any? { |name| @settings.key?(name) }) }
      wanted.to_h { |keyword, _names| [keyword, send(:"build_#{keyword}")] }
    end

    def build_version
      Version::RubyConstant.new(path: version_file, constant: @settings.fetch('version-constant', 'VERSION'))
    end

    def version_file
      path = @settings['version-file'] || discovered_version_file
      invalid!("version-file #{path} does not exist") unless File.file?(path)

      path
    end

    def discovered_version_file
      files = Dir.glob('lib/**/version.rb')
      invalid!("set version-file, since lib holds #{files.empty? ? 'no version.rb' : files.join(' and ')}") unless files.one?

      files.first
    end

    def build_changelog
      format = @settings.fetch('changelog-format', 'automatic')
      invalid!("changelog-format must be #{choices(FORMATS)}") unless FORMATS.include?(format)
      return if format == 'disabled'
      return generated_changelog(format) if @semantic
      return if format == 'automatic' && skipped_changelog?

      require_relative 'changelog'
      format_changelog(format == 'automatic' ? detected_format : format)
    end

    # A semantic release writes its own notes, so only the path of its changelog can change.
    def generated_changelog(format)
      invalid!('changelog-format of a semantic release must be "automatic" or "disabled"') unless format == 'automatic'
      invalid!('a semantic release does not accept placeholder') if @settings.key?('placeholder')

      Changelog::Generated.new(path: changelog_path)
    end

    # GitHub release notes never read the changelog file, so its path is not passed.
    def format_changelog(format)
      notes = format == 'github-release-notes'
      invalid!('github-release-notes does not accept placeholder') if notes && @settings.key?('placeholder')
      invalid!("changelog #{changelog_path} does not exist") unless notes || File.file?(changelog_path)

      options = notes ? {} : { path: changelog_path, placeholder: @settings['placeholder'] }.compact
      Changelog.const_get(CHANGELOGS.fetch(format)).new(**options)
    end

    # As in the sibling libraries, a missing changelog is skipped unless a setting asks for it.
    def skipped_changelog?
      !File.exist?(changelog_path) && !@settings.key?('changelog') && !@settings.key?('placeholder')
    end

    def changelog_path
      @settings.fetch('changelog', 'CHANGELOG.md')
    end

    def detected_format
      content = File.file?(changelog_path) ? File.read(changelog_path) : invalid!("changelog #{changelog_path} does not exist")
      formats = HEADINGS.select { |_format, heading| content.match?(heading) }.keys
      invalid!("set changelog-format, since #{changelog_path} does not show one format") unless formats.one?

      formats.first
    end

    def build_next_version
      value = @settings.fetch('next-version')
      invalid!('next-version must be "patch", "minor", "major", or "disabled"') unless %w[patch minor major disabled].include?(value)

      value == 'disabled' ? nil : value.to_sym
    end

    def build_destinations
      publication(@settings.fetch('destinations'), 'destinations')
    end

    def publication(destinations, name)
      valid = destinations.is_a?(Array) && destinations.all? { |value| DESTINATIONS.include?(value) }
      invalid!("#{name} must be a list of #{DESTINATIONS.map(&:inspect).join(' and ')}") unless valid

      destinations.map(&:to_sym)
    end

    def build_channels
      channels = @settings.fetch('channels')
      valid = channels.is_a?(Hash) && channels.values.all? { |channel| channel.is_a?(Hash) && (channel.keys - %w[destinations keep]).empty? }
      invalid!('channels must map names to objects with optional destinations and keep') unless valid

      channels.to_h { |name, channel| [name, build_channel(name, channel)] }
    end

    def build_channel(name, channel)
      options = {}
      options[:destinations] = publication(channel['destinations'], "channels.#{name}.destinations") if channel.key?('destinations')
      options[:keep] = channel['keep'] if channel.key?('keep')
      Channel.new(**options)
    end

    def build_branches
      @settings.fetch('branches')
    end

    def build_floating_tags
      @settings.fetch('floating-tags')
    end

    def build_branch_updates
      value = @settings.fetch('branch-updates')
      invalid!("branch-updates must be #{choices(BRANCH_UPDATES)}") unless BRANCH_UPDATES.include?(value)

      value.tr('-', '_').to_sym
    end

    def build_tag_updates
      value = @settings.fetch('tag-updates')
      invalid!("tag-updates must be #{choices(TAG_UPDATES)}") unless TAG_UPDATES.include?(value)

      value.to_sym
    end

    def build_version_references
      references('version-references')
    end

    def build_release_references
      references('release-references')
    end

    def build_sbom
      sbom = @settings.fetch('sbom')
      return sbom if sbom.is_a?(String) && !sbom.empty?

      settings = sbom.transform_keys(&:to_sym) if sbom.is_a?(Hash)
      invalid!('sbom must be a path, such as "pkg/example.spdx.json", or { "generate": "cyclonedx" }, which can have an "include" list of paths') unless GeneratedSbom.settings?(settings)

      settings.merge(generate: settings[:generate].to_sym)
    end

    # A list of {"file": path or glob, "pattern": expression with a (?<version>) capture}.
    def references(name)
      list = @settings.fetch(name)
      invalid!("#{name} must be a list of objects with a file and a pattern") unless list.is_a?(Array) && list.all? { |entry| reference?(entry) }

      list.group_by { |entry| entry['file'] }.transform_values { |entries| entries.map { |entry| pattern(entry['pattern'], name) } }
    end

    def reference?(entry)
      entry.is_a?(Hash) && entry.keys.sort == %w[file pattern] && entry.values.all?(String)
    end

    def pattern(source, name)
      Regexp.new(source)
    rescue RegexpError => e
      invalid!("#{name} has an invalid pattern: #{e.message}")
    end
  end
end
