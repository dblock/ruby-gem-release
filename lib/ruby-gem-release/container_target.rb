# frozen_string_literal: true

require_relative 'container_target/publication'
require_relative 'container_target/registry'

module RubyGemRelease
  # One repository of one registry that receives a release's container images.
  #
  # images: are globs over the names of retained release assets, each a `docker save` archive of
  # one platform's image. auth: is :github_token, which logs in as GITHUB_ACTOR with GH_TOKEN or
  # GITHUB_TOKEN and is only for ghcr.io, or :variables, which reads the environment variables that
  # username_variable: and token_variable: name.
  class ContainerTarget
    HOST = /\A[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?(?::\d{1,5})?\z/i
    REPOSITORY_PART = /\A(?!\.{1,2}\z)[a-z0-9._-]+\z/

    # The only registry that may receive the GitHub token.
    GITHUB_REGISTRY = 'ghcr.io'

    attr_reader :registry, :repository, :images, :auth, :username_variable, :token_variable

    def initialize(registry:, repository:, images:, auth: :github_token, username_variable: nil, token_variable: nil)
      @registry = checked_registry(registry)
      @repository = checked_repository(repository)
      @images = checked_images(images)
      @auth = checked_auth(auth)
      @username_variable, @token_variable = checked_variables(username_variable, token_variable)
      refuse_github_token_elsewhere!
    end

    def name
      "#{registry}/#{repository}"
    end

    # The files whose names match images:.
    def select(files)
      selected = files.select { |path| images.any? { |pattern| File.fnmatch?(pattern, File.basename(path), File::FNM_EXTGLOB) } }
      raise Error, "No retained release asset is a container image for #{name}." if selected.empty?

      selected
    end

    # The repository to publish to, with credentials read from the provider's environment.
    def connect(provider)
      Registry.new(origin: origin, repository: repository, credentials: credentials(provider))
    end

    private

    def origin
      "https://#{registry}"
    end

    def credentials(provider)
      return github_credentials(provider) if auth == :github_token

      Credentials.new(required(provider, username_variable), required(provider, token_variable))
    end

    def github_credentials(provider)
      token = provider.fetch('GH_TOKEN', '')
      token = required(provider, 'GITHUB_TOKEN') if token.to_s.empty?
      Credentials.new(required(provider, 'GITHUB_ACTOR'), token)
    end

    def required(provider, variable)
      value = provider.fetch(variable, '')
      raise Error, "Set the #{variable} environment variable to publish to #{name}." if value.to_s.empty?

      value
    end

    def refuse_github_token_elsewhere!
      return unless auth == :github_token && !registry.casecmp?(GITHUB_REGISTRY)

      raise ArgumentError, "Container auth :github_token is only for #{GITHUB_REGISTRY}. " \
                           "Set auth: :variables, username_variable:, and token_variable: for #{registry}."
    end

    def checked_registry(registry)
      return registry.dup.freeze if registry.is_a?(String) && HOST.match?(registry)

      raise ArgumentError, "A container registry must be a host name with an optional port, not #{registry.inspect}."
    end

    def checked_repository(repository)
      return repository.dup.freeze if repository.is_a?(String) && !repository.empty? && repository.split('/', -1).all? { |part| REPOSITORY_PART.match?(part) }

      raise ArgumentError, "A container repository uses lowercase letters, digits, '.', '_', and '-' in parts separated by '/', not #{repository.inspect}."
    end

    def checked_images(images)
      return images.dup.freeze if images.is_a?(Array) && !images.empty? && images.all? { |pattern| pattern.is_a?(String) && !pattern.empty? }

      raise ArgumentError, 'Container images must be a nonempty array of globs over release asset names.'
    end

    def checked_auth(auth)
      return auth if %i[github_token variables].include?(auth)

      raise ArgumentError, 'Container auth must be :github_token or :variables.'
    end

    def checked_variables(*variables)
      if auth == :github_token
        return variables if variables.none?

        raise ArgumentError, 'Container username_variable: and token_variable: need auth: :variables.'
      end
      return variables if variables.all? { |value| value.is_a?(String) && /\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(value) }

      raise ArgumentError, 'Container auth :variables needs username_variable: and token_variable: that name environment variables.'
    end
  end
end
