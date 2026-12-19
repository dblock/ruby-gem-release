# frozen_string_literal: true

module RubyGemRelease
  # The settings of a prerelease channel, declared with `channels: { next: Channel.new }` on `Workflow::RubyGem`.
  # `publish:` lists where each build goes: `:hosting`, the GitHub Release, and `:destination`, the registry.
  # `keep:` is how many of the channel's GitHub Releases to keep; nil keeps them all.
  class Channel
    PUBLISH = %i[hosting destination].freeze

    attr_reader :publish, :keep

    def initialize(publish: [:hosting], keep: nil)
      @publish = check_publish(publish)
      @keep = check_keep(keep)
      freeze
    end

    def publish?(target)
      @publish.include?(target)
    end

    private

    def check_publish(publish)
      valid = publish.is_a?(Array) && !publish.empty? && publish.all? { |value| PUBLISH.include?(value) } && publish.uniq == publish
      raise ArgumentError, "channel publish must be a nonempty list of #{PUBLISH.map(&:inspect).join(' and ')}" unless valid

      publish.dup.freeze
    end

    def check_keep(keep)
      raise ArgumentError, 'channel keep must be a positive Integer or nil' unless keep.nil? || (keep.is_a?(Integer) && keep.positive?)
      raise ArgumentError, 'channel keep removes GitHub Releases, so publish must include :hosting' if keep && !@publish.include?(:hosting)

      keep
    end
  end
end
