# frozen_string_literal: true

module RubyGemRelease
  # A pull request as a release host reports it. The state is :open, :merged, or :closed, and base is the branch it goes to.
  # The merge commit is the one that a merge or a squash made, or the last one of a rebase. It is nil before the merge.
  PullRequest = Data.define(:url, :state, :base, :merge_commit) do
    def initialize(url:, state:, base:, merge_commit: nil)
      super
    end

    def open?
      state == :open
    end

    def merged?
      state == :merged
    end
  end
end
