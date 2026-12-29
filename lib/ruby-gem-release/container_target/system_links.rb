# frozen_string_literal: true

module RubyGemRelease
  class ContainerTarget
    # The symbolic links of an image among the directories of some known paths. A system can link `lib` to `usr/lib`,
    # and a later layer can then write the same file with either name.
    class SystemLinks
      # A path that needs more steps than this goes in a circle.
      MOST = 40

      def initialize(paths)
        @paths = paths
        @directories = paths.flat_map { |path| ancestors(path) }.uniq
        @links = {}
      end

      # Keeps a link only when a known path is below it.
      def add(path, target)
        @links[path] = target if (@directories + @paths).include?(path)
      end

      def delete(path)
        @links.delete(path)
      end

      def delete_below(directory)
        @links.delete_if { |path, _| directory.empty? || path.start_with?("#{directory}/") }
      end

      # The path without links or `..` in it.
      def resolve(path, left = MOST)
        parts = path.split('/') - ['', '.']
        count = (1..parts.size).find { |number| step?(parts.first(number)) }
        return parts.join('/') if count.nil? || left.zero?

        resolve([*followed(*parts.first(count)), *parts.drop(count)].join('/'), left - 1)
      end

      # The path that a link leads to.
      def target(path, link)
        resolve(link.start_with?('/') ? link : File.join(File.dirname(path), link))
      end

      # The known paths that links lead to a place which is not known, with that place. Many systems link directories such
      # as `lib`, so these can be ignored for an image that has none of the files.
      def unknown(ignore_shared:)
        @paths.to_h { |path| [path, resolve(path)] }.reject do |path, target|
          @paths.include?(target) || (ignore_shared && @links.keys.all? { |link| shared?(link) || !below?(path, link) })
        end
      end

      private

      def step?(parts)
        parts.last == '..' || @links.key?(parts.join('/'))
      end

      # Where `..` or a link in a directory leads, which can have links in it.
      def followed(*directory, name)
        return directory[0...-1] if name == '..'

        link = @links.fetch([*directory, name].join('/'))
        link.start_with?('/') ? [link] : [*directory, link]
      end

      # Whether a directory has more than the files of a package manager.
      def shared?(directory)
        !directory.match?(%r{/(apk|dpkg|rpm|pacman)(/|\z)})
      end

      def below?(path, link)
        path == link || path.start_with?("#{link}/")
      end

      def ancestors(path)
        parts = path.split('/')
        (1...parts.size).map { |count| parts.first(count).join('/') }
      end
    end
  end
end
