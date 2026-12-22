# frozen_string_literal: true

module RubyGemRelease
  class ContainerTarget
    # A container image or registry problem, with a message that holds no credentials.
    class Error < RuntimeError; end
  end
end
