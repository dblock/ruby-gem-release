# frozen_string_literal: true

require_relative 'components'

module RubyGemRelease
  module Version
    # A prerelease channel, such as `next`. Each channel release is `<next stable version>-<channel>.<n>`:
    # the Git tag keeps that Semantic Versioning syntax, such as `v0.2.0-next.14`, and the gem gets RubyGems
    # syntax, such as `0.2.0.pre.next.14`, with each hyphen of the channel name as a dot.
    module Channel
      NAME = /\A[a-z][a-z0-9-]*\z/
      BUILD = /\A\d+\.\d+\.\d+\.pre\.([a-z][a-z0-9.]*)\.\d+\z/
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

      # Whether a version input names a channel or can be a build of one. The workflow files use the same test, because
      # they do not know the declared channels.
      def build?(version)
        name?(version) || version.include?('.pre.')
      end

      # The channel this run releases to, or nil for any other release. The version input names it, or is the exact
      # version of a build, which capture has then exported as `RELEASE_CHANNEL_VERSION`.
      # It reads the environment directly, as Git and hosting read `SOURCE_COMMIT` and `DEFAULT_BRANCH`.
      def current(environment = ENV)
        version = environment.fetch('INPUT_VERSION', '').to_s
        return check!(version) if name?(version)

        version[BUILD, 1]&.tr('.', '-') if version == environment.fetch('RELEASE_CHANNEL_VERSION', '')
      end

      # The run's channel. A name must be one of the declared channels, and an exact version that is no build of one is
      # an ordinary prerelease. unsupported names workflows without channels.
      def requested(environment, channels:, unsupported: nil)
        name = environment.fetch('INPUT_VERSION', '').to_s
        return of_build(name, channels) unless name?(name)

        check!(name)
        raise ArgumentError, "#{unsupported} does not support prerelease channels, such as version #{name}" if channels.nil?
        return name if channels.include?(name)

        key = name.include?('-') ? "'#{name}'" : name
        declared = channels.empty? ? "none; declare it with channels: { #{key}: RubyGemRelease::Channel.new }" : channels.join(', ')
        raise ArgumentError, "version #{name} names no declared prerelease channel; declared channels: #{declared}"
      end

      # The one of the channels that version is a build of, or nil.
      def of_build(version, channels)
        channels&.find { |name| parse(version, name) }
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

      # The number of a new build of base, from tags that map names to commits: one more than the highest.
      def next_number(tags, base:, name:)
        pattern = tag_pattern(name, base: base)
        tags.each_key.filter_map { |tag| pattern.match(tag)&.captures&.last }.map { |number| Integer(number, 10) }.max.to_i + 1
      end
    end
  end
end
