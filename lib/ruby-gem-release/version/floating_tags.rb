# frozen_string_literal: true

require_relative 'components'

module RubyGemRelease
  module Version
    # Opt-in Git tags, such as `v1` and `v1.2`, that move to the latest stable release of their version line.
    module FloatingTags
      KINDS = %i[major minor].freeze
      NAME = /\Av(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*))?\z/

      module_function

      def check!(kinds)
        list = kinds.map { |kind| kind.respond_to?(:to_sym) ? kind.to_sym : kind } if kinds.is_a?(Array)
        return list.freeze if list && !list.empty? && list == (list & KINDS)

        raise ArgumentError, 'floating_tags must be a nonempty list of distinct :major and :minor.'
      end

      # The tags a stable version moves, such as v1 and v1.2 for 1.2.3; a prerelease moves none.
      def names(version, kinds)
        return [] if Components.prerelease?(version)

        major, minor, = version.split('.')
        kinds.map { |kind| kind == :major ? "v#{major}" : "v#{major}.#{minor}" }
      end
    end
  end
end
