# frozen_string_literal: true

require_relative '../markdown/source'

module RubyGemRelease
  module Changelog
    class Notes
      include Markdown::Source

      DEFINITION = /\A {0,3}\[[^\]\r\n]+\]:[ \t]*\S[^\r\n]*\z/

      REFERENCES = %i[keep inline].freeze

      # references: :keep, the default, keeps reference links as written; :inline makes resolved ones inline.
      def initialize(path: 'CHANGELOG.md', heading: nil, references: :keep, expand_references: nil)
        raise ArgumentError, 'expand_references: was replaced by references:, which takes :keep or :inline' unless expand_references.nil?

        references = references.to_sym if references.is_a?(String)
        raise ArgumentError, 'references must be :keep or :inline' unless REFERENCES.include?(references)

        @path = path
        @heading = heading || ->(version) { /\A\#{1,6} #{Regexp.escape(version)} \((?!Next\))[^\r\n]*\d[^\r\n]*\)\z/ }
        @references = references
      end

      def read(version)
        content = File.read(@path)
        position = heading(content, @heading.call(version))
        first = line_end(content, position, newline(content))
        last = section_end_position(content, position, heading_prefix(content, position).length)
        section = content[first...last]
        raise ArgumentError, "empty release notes in #{@path}" unless notes?(document(section))

        @references == :inline ? without_definitions(expanded_section(content, first, last)) : section.strip
      end

      private

      # Expanded notes no longer need link reference definitions; drops those trailing the section, as at the end of a file.
      def without_definitions(section)
        lines = section.strip.lines
        lines.pop while lines.any? && (lines.last.strip.empty? || DEFINITION.match?(lines.last.chomp))
        lines.join.strip
      end

      def expanded_section(content, first, last)
        edits = section_edits(content, first, last)
        edits.reverse_each { |range, replacement| content[range] = replacement }
        finish = last + edits.sum { |range, replacement| replacement.length - range.size }
        content[first...finish]
      end

      def section_edits(content, first, last)
        edits = reference_edits(content).select { |range, _replacement| range.begin >= first && range.end <= last }
        edits.reject { |range, _replacement| edits.any? { |other, _value| other != range && other.cover?(range.begin) } }
      end

      def reference_edits(content)
        lines = content.lines
        offsets = line_offsets(lines)
        link_nodes(content).filter_map do |node|
          range = source_range(node, lines, offsets)
          replacement = reference_link(content[range], node)
          [range, replacement] if replacement
        end
      end

      def link_nodes(content)
        nodes = []
        document(content).walk { |node| nodes << node if %i[link image].include?(node.type) }
        nodes
      end

      def source_range(node, lines, offsets)
        position = node.source_position
        start = source_offset(lines, offsets, position.fetch(:start_line), position.fetch(:start_column) - 1)
        finish = source_offset(lines, offsets, position.fetch(:end_line), position.fetch(:end_column))
        start...finish
      end

      def source_offset(lines, offsets, line, column)
        offsets[line - 1] + lines[line - 1].byteslice(0, column).length
      end

      def reference_link(source, node)
        label = source[/\A(!?\[(?:\\.|[^\[\]]|\[[^\]]*\])*\])(?:\[[^\]]*\])?\z/m, 1]
        return unless label

        url = node.url.gsub('&', '&amp;').gsub('<', '%3C').gsub('>', '%3E')
        title = node.title.to_s.empty? ? '' : " #{node.title.dump}"
        "#{label}(<#{url}>#{title})"
      end
    end
  end
end
