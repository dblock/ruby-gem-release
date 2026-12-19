# frozen_string_literal: true

module RubyGemRelease
  # The settings of a prerelease channel, declared with `channels: { next: Channel.new }` on `Workflow::RubyGem`.
  # `publish:` lists where each build goes: `:hosting`, the GitHub Release, and `:destination`, the registry.
  class Channel
    PUBLISH = %i[hosting destination].freeze

    attr_reader :publish

    def initialize(publish: [:hosting])
      valid = publish.is_a?(Array) && !publish.empty? && publish.all? { |value| PUBLISH.include?(value) } && publish.uniq == publish
      raise ArgumentError, "channel publish must be a nonempty list of #{PUBLISH.map(&:inspect).join(' and ')}" unless valid

      @publish = publish.dup.freeze
      freeze
    end

    def publish?(target)
      @publish.include?(target)
    end
  end
end
