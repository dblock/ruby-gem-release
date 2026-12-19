# frozen_string_literal: true

require_relative 'components'

module RubyGemRelease
  module Version
    # A prerelease channel, such as `next`. Each channel release is `<next stable version>-<channel>.<n>`:
    # the Git tag keeps that Semantic Versioning syntax, such as `v0.2.0-next.14`, and the gem gets RubyGems
    # syntax, such as `0.2.0.pre.next.14`, with each hyphen of the channel name as a dot.
    module Channel
      NAME = /\A[a-z][a-z0-9-]*\z/
      RESERVED = %w[major minor patch].freeze
      MESSAGE = 'use lowercase letters, digits, and hyphens, starting with a letter, such as next; ' \
                'each part between hyphens must be nonempty and a number must not have leading zeros'

      module_function

      def check!(name)
        valid = name.is_a?(String) && NAME.match?(name) && Components::WITH_PRERELEASE.match?(gem_version('0.0.0', name, 1))
        hint = '; a version starts with a digit, such as 1.2.0' if name.to_s.match?(/\A[vV]\d/)
        raise ArgumentError, "invalid prerelease channel #{name.inspect}: #{MESSAGE}#{hint}" unless valid
        raise ArgumentError, "invalid prerelease channel #{name.inspect}: #{RESERVED.join(', ')} are reserved version words" if RESERVED.include?(name)

        name
      end

      # The channel a version input names. A version starts with a digit, so a value that starts with a letter names a channel.
      def name?(version)
        version.to_s.match?(/\A[A-Za-z]/)
      end

      # The channel this run releases to, named by the version input, or nil for any other release.
      # It reads the environment directly, as Git and hosting read `SOURCE_COMMIT` and `DEFAULT_BRANCH`.
      def current(environment = ENV)
        version = environment.fetch('INPUT_VERSION', '').to_s
        name?(version) ? check!(version) : nil
      end

      # The run's channel, which must be one of the declared channels; unsupported names workflows without channels.
      def requested(environment, channels:, unsupported: nil)
        name = current(environment)
        return if name.nil?
        raise ArgumentError, "#{unsupported} does not support prerelease channels, such as version #{name}" if channels.nil?
        return name if channels.include?(name)

        key = name.include?('-') ? "'#{name}'" : name
        declared = channels.empty? ? "none; declare it with channels: { #{key}: RubyGemRelease::Channel.new }" : channels.join(', ')
        raise ArgumentError, "version #{name} names no declared prerelease channel; declared channels: #{declared}"
      end

      def gem_version(base, name, number)
        "#{base}.pre.#{name.tr('-', '.')}.#{number}"
      end

      def semver(base, name, number)
        "#{base}-#{name}.#{number}"
      end

      # [base, number] when version is a gem version of the channel, otherwise nil.
      def parse(version, name)
        match = /\A(\d+\.\d+\.\d+)\.pre\.#{Regexp.escape(name.tr('-', '.'))}\.(0|[1-9]\d*)\z/.match(version.to_s)
        [match[1], Integer(match[2], 10)] if match && Components::PATTERN.match?(match[1])
      end

      # The Git tag of a version: Semantic Versioning syntax for a version of the run's channel, otherwise v<version>.
      def tag(version, name: current)
        base, number = name && parse(version, name)
        number ? "v#{semver(base, name, number)}" : "v#{version}"
      end

      # Matches the channel's tags exactly, such as `v0.2.0-next.14`, capturing the base and number.
      def tag_pattern(name, base: nil)
        core = base ? Regexp.escape(base) : '(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)'
        /\Av(#{core})-#{Regexp.escape(name)}\.(0|[1-9]\d*)\z/
      end

      # The build number for base, from tags that map names to commits: the highest number of a tag whose
      # commit the block accepts, so a rerun completes the same prerelease, or else one more than the highest.
      def next_number(tags, base:, name:)
        pattern = tag_pattern(name, base: base)
        numbers = tags.filter_map { |tag, commit| [Integer(pattern.match(tag)[2], 10), commit] if pattern.match?(tag) }
        reused = numbers.filter_map { |number, commit| number if yield commit }.max
        reused || (numbers.map(&:first).max.to_i + 1)
      end
    end
  end
end
