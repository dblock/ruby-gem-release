# frozen_string_literal: true

module RubyGemRelease
  # A pull request as a release host reports it. The state is :open, :merged, or :closed, and base is the branch it goes to.
  PullRequest = Data.define(:url, :state, :base) do
    def open?
      state == :open
    end

    def merged?
      state == :merged
    end
  end
end
