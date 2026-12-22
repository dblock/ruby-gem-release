# frozen_string_literal: true

require 'rubygems'

module RubyGemRelease
  class ContainerTarget
    # The tags a released version takes in a repository.
    module Tags
      STABLE = /\A(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\z/

      def self.stable?(version)
        STABLE.match?(version)
      end

      # A stable version takes its own tag, `major.minor` unless the repository holds a higher patch,
      # and `latest` unless it holds any higher version. A suffixed version takes no tags.
      def self.for(version, existing)
        return [] unless stable?(version)

        higher = higher_than(version, existing)
        minor = version[/\A\d+\.\d+/]
        tags = [version]
        tags << minor if higher.none? { |other| other.start_with?("#{minor}.") }
        tags << 'latest' if higher.empty?
        tags
      end

      def self.higher_than(version, existing)
        current = Gem::Version.new(version)
        existing.grep(STABLE).select { |tag| Gem::Version.new(tag) > current }
      end
      private_class_method :higher_than
    end
  end
end
