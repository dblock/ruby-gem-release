# frozen_string_literal: true

module RubyGemRelease
  # The settings of a prerelease channel, declared with `channels: { next: Channel.new }` on `Workflow::RubyGem`.
  # `publish:` lists where each build goes: `:github`, the GitHub Release, and `:rubygems`, the registry.
  # `keep:` is how many of the channel's GitHub Releases to keep; nil keeps them all.
  class Channel
    PUBLISH = %i[github rubygems].freeze
    # The names that channels took before `:github` and `:rubygems`, still accepted.
    ALIASES = { hosting: :github, destination: :rubygems }.freeze

    # Returns the current name of a publish: value.
    def self.target(value)
      ALIASES.fetch(value, value)
    end

    # Returns a frozen copy of a publish: list, or raises. Stable releases take the same list as channels.
    def self.check_publish!(publish, name:)
      targets = publish.is_a?(Array) ? publish.map { |value| target(value) } : []
      valid = !targets.empty? && (targets - PUBLISH).empty? && targets.uniq == targets
      raise ArgumentError, "#{name} must be a nonempty list of #{PUBLISH.map(&:inspect).join(' and ')}" unless valid

      targets.freeze
    end

    attr_reader :publish, :keep

    def initialize(publish: [:github], keep: nil)
      @publish = self.class.check_publish!(publish, name: 'channel publish')
      @keep = check_keep(keep)
      freeze
    end

    def publish?(target)
      @publish.include?(self.class.target(target))
    end

    private

    def check_keep(keep)
      raise ArgumentError, 'channel keep must be a positive Integer or nil' unless keep.nil? || (keep.is_a?(Integer) && keep.positive?)
      raise ArgumentError, 'channel keep removes GitHub Releases, so publish must include :github' if keep && !@publish.include?(:github)

      keep
    end
  end
end
