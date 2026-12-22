# frozen_string_literal: true

module RubyGemRelease
  class Publisher
    def authenticate!(provider:); end

    def publish!(release, package:)
      raise NotImplementedError, "#{self.class} must implement publish!"
    end

    def published?(_release, **)
      raise ArgumentError, "#{self.class} must implement published? to verify recovery"
    end

    def authentication
      nil
    end
  end
end
