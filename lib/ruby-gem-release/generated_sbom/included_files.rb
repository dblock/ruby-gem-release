# frozen_string_literal: true

require_relative '../globs'
require_relative 'included_file'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # What the project's own CycloneDX files add to a generated SBOM.
    class IncludedFiles
      # The entries are paths and globs, relative to the repository.
      def initialize(entries)
        @globs = Globs.new(entries, setting: 'sbom includes')
      end

      # Reads the files, which the project's build may have only just written.
      def read(root)
        paths = @globs.select(root)
        check_names!(paths.map { |path| File.basename(path) })
        @files = paths.map { |path| IncludedFile.new(path, root: root) }
        self
      end

      # The references of the components that the main component depends on.
      def references
        @files.flat_map(&:references)
      end

      def components
        @files.flat_map(&:components)
      end

      def dependencies
        @files.flat_map(&:dependencies)
      end

      private

      # Each reference starts with a file name and a number sign.
      def check_names!(names)
        duplicate = names.detect { |name| names.count(name) > 1 }
        raise "sbom includes two files with the name #{duplicate}. Rename one." if duplicate

        ambiguous = names.find { |name| name.include?('#') }
        raise "sbom includes the file #{ambiguous}, whose name cannot have a #. Rename it." if ambiguous
      end
    end
  end
end
