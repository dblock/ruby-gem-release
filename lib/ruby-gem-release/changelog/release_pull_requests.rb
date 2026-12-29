# frozen_string_literal: true

require_relative '../version/components'

module RubyGemRelease
  module Changelog
    # Leaves the pull requests of earlier releases out of the notes that GitHub generates. They bring no change of their own.
    module ReleasePullRequests
      ENTRY = %r{\A\* Release (?<version>\S+) by @\S+ in (?<url>https://\S+/pull/\d+)\s*\z}
      LINK = %r{\A\* .* in (?<url>https://\S+/pull/\d+)\s*\z}
      HEADING = /\A[ \t]{0,3}(?<marks>\#{1,6})(?:[ \t]|\z)/
      LAST = /\A[ \t]*\*\*Full Changelog\*\*/

      def self.strip(notes)
        lines = notes.lines(chomp: true)
        urls = lines.filter_map { |line| release_url(line) }
        return notes if urls.empty?

        kept = lines.reject { |line| urls.include?(line[LINK, :url]) }
        without_empty_sections(kept).join("\n").gsub(/\n{3,}/, "\n\n").strip
      end

      def self.release_url(line)
        entry = ENTRY.match(line)
        entry[:url] if entry && Version::Components::WITH_PRERELEASE.match?(entry[:version])
      end

      # Goes from the end, so a heading whose subsections are all gone is gone too.
      def self.without_empty_sections(lines)
        lines.reverse.each_with_object([]) do |line, kept|
          following = kept.reverse.find { |other| other.match?(/\S/) }
          kept << line unless HEADING.match?(line) && empty_section?(line, following)
        end.reverse
      end

      def self.empty_section?(heading, following)
        return true if following.nil? || LAST.match?(following)

        level = following[HEADING, :marks]&.length
        !level.nil? && level <= heading[HEADING, :marks].length
      end

      private_class_method :release_url, :without_empty_sections, :empty_section?
    end
  end
end
