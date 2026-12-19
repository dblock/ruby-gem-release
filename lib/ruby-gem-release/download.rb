# frozen_string_literal: true

require 'uri'

module RubyGemRelease
  # One file source the release downloads before building: artifacts of the current
  # GitHub Actions run, assets of a published release of this repository, or one
  # HTTPS file pinned by SHA-256. Each entry names exactly one source and an
  # `into:` directory.
  class Download
    # The largest single download, such as an artifact ZIP or a release asset, and the largest extracted artifact.
    LIMIT = 1024 * 1024 * 1024
    GLOB = /[*?\[{]/

    attr_reader :artifact, :release, :asset, :url, :sha256, :name, :into

    def initialize(into:, artifact: nil, release: nil, asset: nil, url: nil, sha256: nil, name: nil)
      @into = checked_into(into)
      sources = { artifact: artifact, release: release, url: url }.compact
      raise ArgumentError, 'each download takes exactly one of artifact:, release:, or url:' unless sources.one?

      send(:"configure_#{sources.keys.first}", artifact: artifact, release: release, asset: asset, url: url, sha256: sha256, name: name)
      freeze
    end

    def source
      return :artifact if @artifact
      return :release if @release

      :url
    end

    # Whether a name matches a pattern: exact without glob characters, otherwise a glob with braces.
    def self.match?(pattern, name)
      pattern.match?(GLOB) ? File.fnmatch?(pattern, name, File::FNM_EXTGLOB) : pattern == name
    end

    def self.filename?(value)
      value.is_a?(String) && !value.empty? && !%w[. ..].include?(value) && !value.casecmp?('.git') && !value.match?(%r{[/\\:]|[[:cntrl:]]})
    end

    private

    def configure_artifact(artifact:, asset:, sha256:, name:, **)
      raise ArgumentError, 'an artifact download takes only artifact: and into:' if asset || sha256 || name

      @artifact = checked_pattern(artifact, 'artifact')
    end

    def configure_release(release:, asset:, sha256:, name:, **)
      raise ArgumentError, 'a release download takes only release:, asset:, and into:' if sha256 || name
      raise ArgumentError, 'download release: must be a tag' unless tag?(release)
      raise ArgumentError, 'a release download requires asset:' if asset.nil?

      @release = release.dup.freeze
      @asset = checked_pattern(asset, 'asset')
    end

    def tag?(release)
      release.is_a?(String) && !['', '.', '..'].include?(release) && !release.match?(/[[:cntrl:]]/)
    end

    def configure_url(url:, asset:, sha256:, name:, **)
      raise ArgumentError, 'a URL download takes only url:, sha256:, name:, and into:' if asset

      @url = checked_url(url)
      @sha256 = checked_sha256(sha256)
      @name = (name || URI(@url).path.split('/').last).to_s.freeze
      raise ArgumentError, "a URL download needs a file name: set name: when the URL path doesn't end in one" unless self.class.filename?(@name)
    end

    def checked_sha256(sha256)
      raise ArgumentError, 'a URL download requires a 64-digit hexadecimal sha256:' unless sha256.is_a?(String) && sha256.match?(/\A\h{64}\z/)

      sha256.downcase.freeze
    end

    def checked_url(url)
      uri = URI.parse(url) if url.is_a?(String)
      valid = uri.is_a?(URI::HTTPS) && !uri.host.to_s.empty? && uri.userinfo.nil? && uri.fragment.nil?
      raise ArgumentError, 'download url: must be an HTTPS URL without credentials or a fragment' unless valid

      url.dup.freeze
    rescue URI::InvalidURIError
      raise ArgumentError, 'download url: must be an HTTPS URL without credentials or a fragment'
    end

    def checked_pattern(value, label)
      raise ArgumentError, "download #{label}: must be a nonempty name or glob" unless value.is_a?(String) && !value.empty? && !value.match?(/[[:cntrl:]]/)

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
