# frozen_string_literal: true

module RubyGemRelease
  # The settings of a prerelease channel, declared with `channels: { next: Channel.new }` on `Workflow::RubyGem`.
  # `destinations:` lists where each build goes: `:github`, the GitHub Release, and `:rubygems`, the registry.
  # `keep:` is how many of the channel's GitHub Releases to keep; nil keeps them all.
  class Channel
    DESTINATIONS = %i[github rubygems].freeze

    # Returns a frozen copy of a destinations: list, or raises. Stable releases take the same list as channels.
    def self.check_destinations!(destinations, name:)
      valid = destinations.is_a?(Array) && !destinations.empty? && (destinations - DESTINATIONS).empty? && destinations.uniq == destinations
      raise ArgumentError, "#{name} must be a nonempty list of #{DESTINATIONS.map(&:inspect).join(' and ')}" unless valid

      destinations.dup.freeze
    end

    attr_reader :destinations, :keep

    def initialize(destinations: [:github], keep: nil)
      @destinations = self.class.check_destinations!(destinations, name: 'channel destinations')
      @keep = check_keep(keep)
      freeze
    end

    def destination?(destination)
      @destinations.include?(destination)
    end

    private

    def check_keep(keep)
      raise ArgumentError, 'channel keep must be a positive Integer or nil' unless keep.nil? || (keep.is_a?(Integer) && keep.positive?)
      raise ArgumentError, 'channel keep removes GitHub Releases, so destinations must include :github' if keep && !@destinations.include?(:github)

      keep
    end
  end
end
