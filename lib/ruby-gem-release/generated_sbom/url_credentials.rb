# frozen_string_literal: true

require_relative '../sbom'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # Removes the user names and passwords of the URLs in a text.
    #
    # In a URL, only the characters `/`, `?`, `#`, and `@` themselves end a user name or password. Their codes, such as
    # `%2F`, are part of it. A URL in the qualifier of a package URL, or in the query of another URL, can be encoded as
    # a whole. It is decoded once and then read by the same rule, so what was encoded twice is still part of it.
    class UrlCredentials
      # A password can be longer than what would be removed.
      class Ambiguous < StandardError; end

      # Tools read a URL of the web with any number of slashes, but a file has no host.
      PLAIN = %r{(?:(?<![a-z0-9+.-])file://|[a-z][a-z0-9+.-]*:[/\\]{2,}|(?:https?|ftps?|wss?):[/\\])}i
      ENCODED_SLASH = /%(?:25)*(?:2f|5c)/i
      SLASH = %r{(?:[/\\]|#{ENCODED_SLASH})}
      ENCODED = /[a-z][a-z0-9+.-]*(?:%(?:25)*3a#{SLASH}{2}|:#{ENCODED_SLASH}#{SLASH}|:#{SLASH}#{ENCODED_SLASH})/i
      # The next qualifier of a package URL. Another `&` belongs to the value.
      QUALIFIER = /&(?=[a-z][a-z0-9._-]*=)/i
      ADDRESS = /\A\[[\h:.%]*\]/
      # What follows an `@` in a path and is not a host: a digest, a commit, or a version.
      REFERENCE = /\A(?:(?:sha\d+:)?\h{40,}|v?\d+\.\d+\.\d+(?:[-+][0-9a-z.+-]*)?)(?:[^0-9a-z.:]|\z)/i
      # A sentence can go on after a port.
      PUNCTUATION = /(?<=:)(\d{1,5})[^\w@%:]+\z/
      private_constant :PLAIN, :ENCODED_SLASH, :SLASH, :ENCODED, :QUALIFIER, :ADDRESS, :REFERENCE, :PUNCTUATION

      # A text that is only a URL has no spaces, so one in it can be part of a password.
      def self.remove(text, url: false)
        new(url || text.b.match?(/\A#{PLAIN}\S*\z/)).remove(text.b).force_encoding(text.encoding)
      end

      def initialize(url)
        @url = url
      end

      def remove(text)
        return package(text) if text.match?(/\Apkg:/i)

        encoded(plain(text))
      end

      private

      def package(text)
        head, mark, qualifiers = text.partition('?')
        values = qualifiers.split(QUALIFIER, -1)
        values = values.each_with_index.map { |value, index| qualifier(value, values.drop(index + 1).join('&')) }
        "#{encoded(plain(head))}#{mark}#{values.join('&')}"
      end

      def qualifier(text, others)
        name, mark, value = text.partition('=')
        # Another qualifier ends a URL whose host has nothing that can be the start of a password.
        check_end!(decode(value), others.match?(/\A[a-z][a-z0-9._-]*=/i) && !decode(value).sub(PLAIN, '').include?(':') ? '' : decode(others))
        # The fragment is a path in the package, but it can also be the rest of a password.
        whole.remove(decode(value))
        "#{name}#{mark}#{value.split('#', -1).map { |part| clean(part) }.join('#')}"
      end

      # A URL that is encoded in the text of another one, or in any text.
      def encoded(text)
        text.gsub(/#{ENCODED}#{@url ? /[^&]*/ : /[^&\s"<>]*/}/) do |match|
          check_end!(decode(match), Regexp.last_match.post_match[@url ? /\A.*/m : /\A\S*/])
          clean(match)
        end
      end

      # Keeps a value without credentials as it is written.
      def clean(value)
        decoded = decode(value)
        removed = whole.remove(decoded)
        removed == decoded ? value : encode(removed)
      end

      def whole
        self.class.new(true)
      end

      # A URL that ends within its host can go on in the text after it, with the rest of a password.
      def check_end!(text, rest)
        start = text.rindex(PLAIN) or return
        authority = text[start..].sub(PLAIN, '')
        return if authority.match?(%r{[/?#\\@]})

        raise Ambiguous if rest.match?(%r{\A[^/?#\\@]*@}) || (!port?(authority) && rest.include?('@'))
      end

      # The last URL comes first, so that one in the query of another is clean when the outer one is checked.
      def plain(text)
        starts = text.enum_for(:scan, PLAIN).map { Regexp.last_match.end(0) }
        starts.unshift(2) if @url && text.start_with?('//')
        starts.reverse.reduce(text) { |cleaned, start| cleaned[0, start] + without_user(cleaned[start..], nested: cleaned[0, start].match?(/\?\S*\z/)) }
      end

      # The text starts after the slashes of a URL, which can be in the query of another one.
      def without_user(text, nested:)
        authority = text[@url ? %r{\A[^/?#\\]*} : %r{\A[^/?#\\\s]*}]
        return text if quoted?(authority)

        user, mark, host = (@url ? authority : authority.sub(PUNCTUATION, '\1')).rpartition('@')
        # The user can be the next parameter of the outer query.
        raise Ambiguous if nested && user.match?(/&[a-z][a-z0-9._-]*=/i)

        check!(user, host, text[authority.size..])
        mark.empty? ? text : "#{host}#{text[authority.size..]}"
      end

      # In a text such as HTML, a quote or bracket ends a URL.
      def quoted?(authority)
        !@url && authority.match?(/\A[a-z0-9.-]*(?::\d+)?["<>]/i)
      end

      # A password can have one of these characters only when it is encoded, but people forget that.
      def check!(user, host, rest)
        raise Ambiguous if !port?(host) && rest.include?('@')
        return unless password?(user, host)

        rest = rest[/\A\S*/] unless @url
        raise Ambiguous if rest.enum_for(:scan, '@').any? { password_end?(Regexp.last_match.pre_match, Regexp.last_match.post_match) }
      end

      # What looks like a port can also be the start of a password.
      def password?(user, host)
        user.include?(':') || (host.include?(':') && !host.match?(ADDRESS))
      end

      # After a slash, an `@` starts the scope of a package.
      def password_end?(before, after)
        !before.end_with?('/') && !after.match?(REFERENCE)
      end

      # Whether a host has a port or none, and not the start of a password.
      def port?(host)
        host.sub(ADDRESS, '').match?(/\A[^:]*(?::\d{0,5})?\z/)
      end

      def decode(text)
        text.gsub(/%\h\h/) { |code| code[1..].hex.chr.b }
      end

      # Package URLs do not encode the colon and slash.
      def encode(text)
        text.gsub(%r{[^A-Za-z0-9._~:/-]}n) { |byte| format('%%%02X', byte.ord) }
      end
    end
  end
end
