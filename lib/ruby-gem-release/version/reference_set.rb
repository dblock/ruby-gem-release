# frozen_string_literal: true

require_relative 'workflow_files'

module RubyGemRelease
  module Version
    # Files whose version references a release updates: a map of file paths or `Dir.glob` patterns to
    # regular expressions that capture the version as `version`. Every pattern must match at least
    # once in the files of its path or glob, so a stale pattern fails instead of being skipped.
    class ReferenceSet
      GLOB = /[*?\[\]{}]/
      Entry = Data.define(:name, :selector, :pattern)

      def initialize(references, name:)
        raise ArgumentError, "#{name} must map file paths or globs to arrays of regular expressions with a named version capture" unless valid?(references)

        @entries = references.flat_map { |selector, patterns| patterns.map { |pattern| Entry.new(name: name, selector: selector, pattern: pattern) } }.freeze
      end

      # Combines sets, applying their patterns in order; errors still name the keyword of each pattern.
      def +(other)
        self.class.allocate.tap { |combined| combined.instance_variable_set(:@entries, (@entries + other.entries).freeze) }
      end

      # Sets every reference to the version. Reads and checks every file before writing any.
      # A match in a workflow file raises, because a workflow cannot push a change to it. tag_only: accepts one
      # that has the version already, because no later development version changes it.
      def update!(version, tag_only: false)
        contents = {}
        @entries.each { |entry| apply(entry, contents, version, tag_only) }
        contents.each { |path, content| File.write(path, content) unless File.read(path) == content }
      end

      protected

      attr_reader :entries

      private

      def valid?(references)
        references.is_a?(Hash) && !references.empty? && references.all? { |selector, patterns| selector.is_a?(String) && !selector.empty? && valid_patterns?(patterns) }
      end

      def valid_patterns?(patterns)
        patterns.is_a?(Array) && !patterns.empty? && patterns.all? { |pattern| pattern.is_a?(Regexp) && pattern.names.include?('version') }
      end

      def apply(entry, contents, version, tag_only)
        matches = paths(entry).sum do |path|
          content = contents[path] || File.read(path)
          contents[path], count = replaced(content, entry, version)
          check_workflow_file!(entry, path, changed: contents[path] != content, tag_only: tag_only) if count.positive?
          count
        end
        raise ArgumentError, "#{entry.name} pattern #{entry.pattern.inspect} matches nothing in #{entry.selector}" if matches.zero?
      end

      def check_workflow_file!(entry, path, changed:, tag_only:)
        WorkflowFiles.refuse!(path, name: entry.name, pattern: entry.pattern) if changed || !tag_only
      end

      def paths(entry)
        paths = selected(entry.selector)
        raise ArgumentError, "#{entry.name} #{missing(entry.selector)}" if paths.empty?

        paths.map { |path| File.realpath(path) }.uniq
      end

      def selected(selector)
        (selector.match?(GLOB) ? Dir.glob(selector) : [selector]).select { |path| File.file?(path) }
      end

      def missing(selector)
        selector.match?(GLOB) ? "glob #{selector} matches no file" : "file #{selector} does not exist"
      end

      # Returns the updated content and the number of matches.
      def replaced(content, entry, version)
        count = 0
        updated = content.gsub(entry.pattern) do
          count += 1
          replace_capture(Regexp.last_match, entry, version)
        end
        [updated, count]
      end

      def replace_capture(match, entry, version)
        raise ArgumentError, "#{entry.name} pattern #{entry.pattern.inspect} matched without its version capture" unless match.begin(:version)

        start = match.begin(:version) - match.begin(0)
        text = match[0]
        text[0...start] + version + text[(start + match[:version].length)..]
      end
    end
  end
end
