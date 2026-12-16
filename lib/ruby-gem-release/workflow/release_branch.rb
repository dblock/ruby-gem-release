# frozen_string_literal: true

require_relative '../execution_provider'
require_relative '../source_control/git'

module RubyGemRelease
  module Workflow
    # The branches a release may run from, and the branch this run is on.
    # Without branches, only the default branch is allowed.
    class ReleaseBranch
      def initialize(provider: ExecutionProvider.current, branches: nil)
        validate!(branches) unless branches.nil?
        @provider = provider
        @branches = branches&.dup&.freeze
      end

      def check!
        ref = @provider.ref
        return if allowed.any? { |name| ref == "refs/heads/#{name}" }

        raise(@branches ? 'Releases must run from an explicitly allowed branch' : 'Releases must run from the default branch')
      end

      # The allowed non-default branch this run is on. It is nil on the
      # default branch, without branches, and when no ref is known, such as
      # when a Rakefile is loaded outside a release.
      def name
        return unless @branches

        branch = current_ref&.delete_prefix('refs/heads/')
        branch if @branches.include?(branch) && branch != @provider.fetch('DEFAULT_BRANCH', nil)
      end

      private

      def validate!(branches)
        valid = branches.is_a?(Array) && !branches.empty? && branches.all?(String)
        raise ArgumentError, 'branches must be a nonempty array of explicit branch names' unless valid

        branches.each { |name| SourceControl::Git.command('check-ref-format', '--branch', name) }
      end

      def allowed
        @branches || [@provider.fetch('DEFAULT_BRANCH')]
      end

      def current_ref
        @provider.ref
      rescue KeyError
        nil
      end
    end
  end
end
