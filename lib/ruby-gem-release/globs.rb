# frozen_string_literal: true

module RubyGemRelease
  # Selects files of the repository by path or glob. `*` and `?` match inside one path segment, and `**` as a whole
  # segment matches any number of them. `[abc]`, `[a-z]`, `[!a]`, and `{a,b}` work too, and nothing else is special.
  # `Dir.glob` differs: it skips hidden files, follows the file system on letter case, and accepts malformed globs.
  class Globs
    # One path or glob. Raises an error with the reason when it is malformed or leaves the repository.
    class Entry
      attr_reader :text

      def initialize(text)
        @text = text
        check!
        @pattern = Pattern.new(text).to_regexp if text.match?(/[*?\[{}]/)
      end

      # The path that equals the entry, or else each path that its glob matches.
      def select(paths)
        return [@text] if paths.include?(@text)

        @pattern ? paths.grep(@pattern) : []
      end

      private

      def check!
        raise ArgumentError, 'it is empty' if @text.empty?
        raise ArgumentError, 'it must be a relative path' if @text.match?(%r{\A(?:/|[A-Za-z]:/)})
        raise ArgumentError, 'it has a backslash; separate paths with /' if @text.include?('\\')

        check_segments!(@text.split('/'))
      end

      def check_segments!(segments)
        # Braces can hold a segment too.
        names = @text.include?('{') ? @text.split(%r{[/{,}]}) : segments
        raise ArgumentError, 'it has a .. segment' if names.include?('..')
        raise ArgumentError, '** must be a whole path segment' if segments.any? { |segment| segment.include?('**') && segment != '**' }
      end
    end

    # The regular expression of a glob.
    class Pattern
      def initialize(glob)
        @glob = glob
      end

      def to_regexp
        depth = 0
        source = tokens.map do |token|
          depth += { '{' => 1, '}' => -1 }.fetch(token, 0)
          raise ArgumentError, 'it has a } without a {' if depth.negative?

          translate(token, depth)
        end
        raise ArgumentError, 'it has an unclosed {' if depth.positive?

        Regexp.new("\\A#{source.join}\\z")
      end

      private

      # Each is a `**` with the slashes around it, a class, or one character.
      def tokens
        @glob.scan(%r{/\*\*(?:/\*\*)*(?=/)|\*\*/|\*\*|\[!?\]?[^\]]*\]|.}m)
      end

      def translate(token, depth)
        case token
        when '**/' then '(?:[^/]+/)*'
        when '**' then '.+'
        when %r{\A/\*\*} then '(?:/[^/]+)*'
        when '*' then '[^/]*'
        when '?' then '[^/]'
        when /\A\[/ then character_class(token[1..].delete_suffix(']'))
        else alternatives(token, depth)
        end
      end

      def alternatives(token, depth)
        return { '{' => '(?:', '}' => ')' }[token] if %w[{ }].include?(token)

        token == ',' && depth.positive? ? '|' : Regexp.escape(token)
      end

      # A class never matches a slash.
      def character_class(body)
        negated = body.start_with?('!')
        body = body.delete_prefix('!')
        raise ArgumentError, 'it has an unclosed [' if body.empty?

        ranges = body.scan(/(.)-(.)|(.)/m).map { |first, last, single| single ? escape(single) : range(first, last) }
        "(?!/)[#{'^' if negated}#{ranges.join}]"
      end

      def range(first, last)
        raise ArgumentError, "it has the range #{first}-#{last}, which is in the wrong order" if first > last

        "#{escape(first)}-#{escape(last)}"
      end

      # Two ampersands in a class are an operator in Ruby.
      def escape(character)
        character == '&' ? '\\&' : Regexp.escape(character)
      end
    end
    private_constant :Pattern

    # The setting names the entries in errors, such as `sbom includes`.
    def initialize(entries, setting:)
      @setting = setting
      @entries = entries.map { |text| entry(text) }
    end

    # The sorted paths of the regular files that the entries select, each once.
    def select(root)
      files, links = walk(root)
      @entries.flat_map do |entry|
        entry.select(files + links).tap { |selected| check!(entry, selected, links) }
      end.uniq.sort
    rescue SystemCallError => e
      raise "The files of the repository cannot be searched for what #{@setting}. #{e.message}"
    end

    private

    def check!(entry, selected, links)
      raise "#{@setting} #{entry.text.inspect}, which matches no file." if selected.empty?

      link = (selected & links).first
      raise "#{@setting} #{link.inspect}, which must be a regular file, not a symbolic link." if link
    end

    # An entry with a URL can hold a password, so the error does not show it.
    def entry(text)
      raise ArgumentError, "#{@setting} a URL, which must be a path or glob inside the repository." if text.include?('://')

      Entry.new(text.delete_prefix('./'))
    rescue ArgumentError => e
      raise if text.include?('://')

      raise ArgumentError, "#{@setting} #{text.inspect}, which is not a path or glob inside the repository: #{e.message}."
    end

    # The regular files and the symbolic links, which are not followed. A name in another encoding cannot match.
    def walk(root, base = '', files = [], links = [])
      Dir.children(File.join(root, base), encoding: Encoding::UTF_8).each do |name|
        next if name == '.git' || !name.valid_encoding?

        path = "#{base}#{name}"
        case File.lstat(File.join(root, path)).ftype
        when 'directory' then walk(root, "#{path}/", files, links)
        when 'link' then links << path
        when 'file' then files << path
        end
      end
      [files, links]
    end
  end
end
