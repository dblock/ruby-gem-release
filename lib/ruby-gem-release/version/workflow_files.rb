# frozen_string_literal: true

module RubyGemRelease
  module Version
    # Files in `.github/workflows`. GitHub rejects a push that changes one with the token of a workflow,
    # also a push of only a tag, so a release must not change them.
    module WorkflowFiles
      PATTERN = %r{\A(?<root>.*)/(?<path>\.github/workflows/.+)\z}mi

      # Raises for a workflow file, given its real path, at the root of a Git repository.
      def self.refuse!(path, name:, pattern:)
        match = PATTERN.match(path)
        return unless match && File.exist?(File.join(match[:root], '.git'))

        raise ArgumentError, "#{name} pattern #{pattern.inspect} matches in #{match[:path]}, and the token of a workflow cannot push a change to it; " \
                             'use a file or glob that does not select it.'
      end
    end
  end
end
