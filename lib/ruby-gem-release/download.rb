# frozen_string_literal: true

module RubyGemRelease
  # One file source the release downloads before building, into an `into:` directory.
  # Use a subclass: `Download::Artifact` for artifacts of the current GitHub Actions
  # run, `Download::ReleaseAsset` for assets of a published release of this
  # repository, or `Download::Url` for one HTTPS file pinned by SHA-256.
  class Download
    # The largest single download, such as an artifact ZIP or a release asset, and the largest extracted artifact.
    LIMIT = 1024 * 1024 * 1024
    GLOB = /[*?\[{]/

    attr_reader :into

    # Subclasses set their own fields first, then call super, which freezes the entry.
    def initialize(into:)
      raise ArgumentError, 'use a Download subclass: Download::Artifact, Download::ReleaseAsset, or Download::Url' if instance_of?(Download)

      @into = checked_into(into)
      freeze
    end

    # Internal: called by `Downloads`. Fetches the files with a fetcher such as `Download::GitHub`, writes them with a `Download::Writer`, and returns the written files.
    def download(fetcher, writer)
      raise NotImplementedError, "#{self.class} must implement download"
    end

    # Whether a name matches a pattern: exact without glob characters, otherwise a glob with braces.
    def self.match?(pattern, name)
      pattern.match?(GLOB) ? File.fnmatch?(pattern, name, File::FNM_EXTGLOB) : pattern == name
    end

    def self.filename?(value)
      value.is_a?(String) && !value.empty? && !%w[. ..].include?(value) && !value.casecmp?('.git') && !value.match?(%r{[/\\:]|[[:cntrl:]]})
    end

    private

    def checked_pattern(value, label)
      raise ArgumentError, "download #{label} must be a nonempty name or glob" unless value.is_a?(String) && !value.empty? && !value.match?(/[[:cntrl:]]/)

      value.dup.freeze
    end

    def checked_into(into)
      raise ArgumentError, 'download into: must be a repository-relative directory outside .git' unless relative_directory?(into)

      into.delete_suffix('/').freeze
    end

    def relative_directory?(into)
      return false unless into.is_a?(String) && !into.start_with?('/') && !into.match?(/[\\[:cntrl:]]/)

      parts = into.delete_suffix('/').split('/', -1)
      !parts.empty? && parts.none? { |part| unsafe_part?(part) }
    end

    def unsafe_part?(part)
      part.empty? || %w[. ..].include?(part) || part.casecmp?('.git')
    end
  end
end
