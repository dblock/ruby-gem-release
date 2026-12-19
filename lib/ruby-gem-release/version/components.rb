# frozen_string_literal: true

module RubyGemRelease
  module Version
    module Components
      # A stable version, MAJOR.MINOR.PATCH without leading zeros.
      PATTERN = /\A(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\z/
      # A RubyGems prerelease suffix: dot-separated segments, the first starting with a letter, such as `rc1` or `beta.2`.
      PRERELEASE = /[A-Za-z][A-Za-z0-9]*(?:\.(?:[A-Za-z][A-Za-z0-9]*|0|[1-9]\d*))*/
      # A stable version or a prerelease, such as 1.2.0.rc1.
      WITH_PRERELEASE = /\A(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:\.(#{PRERELEASE.source}))?\z/
      MESSAGE = 'expected MAJOR.MINOR.PATCH or a prerelease such as MAJOR.MINOR.PATCH.rc1'

      def self.prerelease?(version)
        match = WITH_PRERELEASE.match(version) if version.is_a?(String)
        raise ArgumentError, "invalid version: #{version.inspect}; #{MESSAGE}" unless match

        !match[4].nil?
      end

      # The next stable version, or from a prerelease the next prerelease of the same version for any part,
      # such as 1.2.0.rc2 after 1.2.0.rc1. A prerelease ending without a number gets 1 appended.
      def next_version(part: :patch, from: read)
        index = { 'major' => 0, 'minor' => 1, 'patch' => 2 }.fetch(part.to_s) do
          raise ArgumentError, 'bump part must be major, minor, or patch'
        end
        parts, prerelease = parse_prerelease(from)
        return "#{parts.join('.')}.#{next_prerelease(prerelease)}" if prerelease

        parts[index] += 1
        ((index + 1)...parts.size).each { |i| parts[i] = 0 }
        parts.join('.')
      end

      private

      def parse(value)
        parse_prerelease(value).first
      end

      def parse_prerelease(value)
        match = WITH_PRERELEASE.match(value) if value.is_a?(String)
        raise ArgumentError, "invalid version: #{value.inspect}; #{MESSAGE}" unless match

        [match.captures.first(3).map(&:to_i), match[4]]
      end

      def next_prerelease(prerelease)
        prerelease.sub(/(\d*)\z/) { (Regexp.last_match(1).empty? ? 0 : Regexp.last_match(1).to_i).succ.to_s }
      end
    end
  end
end
