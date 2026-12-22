# frozen_string_literal: true

require 'net/http'
require 'json'
require 'uri'

module RubyGemRelease
  # The RubyGems trusted publishers of a gem that already exists, for GitHub Actions.
  # RubyGems has no API to create the pending trusted publisher of a new gem.
  class TrustedPublishers
    TYPE = 'OIDC::TrustedPublisher::GitHubAction'
    FIELDS = %i[repository workflow environment workflow_repository].freeze

    class GemNotFound < StandardError; end

    # `workflow_repository` is the repository of a reusable workflow, or nil when the workflow is the repository's own.
    Publisher = Struct.new(*FIELDS, :id, keyword_init: true) do
      def same?(other)
        FIELDS.all? { |field| self[field] == other[field] }
      end

      def description
        text = "#{repository} with workflow #{workflow}"
        text = "#{text} and environment #{environment}" if environment
        workflow_repository ? "#{text}, from the reusable workflow of #{workflow_repository}" : text
      end

      def attributes
        owner, name = repository.split('/', 2)
        workflow_owner, workflow_name = workflow_repository&.split('/', 2)
        { repository_owner: owner, repository_name: name, workflow_filename: workflow, environment: environment,
          workflow_repository_owner: workflow_owner, workflow_repository_name: workflow_name }.compact
      end

      def self.parse(entry)
        values = entry.fetch('trusted_publisher')
        workflow_repository = values.values_at('workflow_repository_owner', 'workflow_repository_name')
        new(id: entry['id'], repository: values.values_at('repository_owner', 'repository_name').join('/'),
            workflow: values.fetch('workflow_filename'), environment: values['environment'],
            workflow_repository: (workflow_repository.join('/') if workflow_repository.all?))
      end
    end

    # `key` is an API key with the configure_trusted_publishers scope. `otp` is called when RubyGems asks for a code.
    def initialize(key:, otp:)
      @key = key
      @otp = otp
      @code = nil
    end

    def list(gem)
      body = request(Net::HTTP::Get, gem)
      raise 'RubyGems returned an invalid trusted publisher list.' unless body.is_a?(Array)

      body.map { |entry| Publisher.parse(entry) }
    rescue KeyError
      raise 'RubyGems returned an invalid trusted publisher list.'
    end

    # Returns the publisher that RubyGems holds, and whether this call created it.
    def add(gem, publisher)
      existing = list(gem).find { |candidate| candidate.same?(publisher) }
      return [existing, false] if existing

      request(Net::HTTP::Post, gem, trusted_publisher_type: TYPE, trusted_publisher: publisher.attributes)
      [publisher, true]
    end

    private

    def request(method, gem, payload = nil)
      response = send_request(method, gem, payload)
      if otp_requested?(response)
        @code = @otp.call
        response = send_request(method, gem, payload)
      end
      check!(response, gem)
      JSON.parse(response.body)
    rescue JSON::ParserError
      raise 'RubyGems returned a response that is not JSON.'
    end

    def send_request(method, gem, payload)
      uri = URI("https://rubygems.org/api/v1/gems/#{gem}/trusted_publishers")
      request = method.new(uri)
      request['Authorization'] = @key
      request['Accept'] = 'application/json'
      request['OTP'] = @code if @code
      if payload
        request['Content-Type'] = 'application/json'
        request.body = JSON.generate(payload)
      end
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 30, max_retries: 0) { |http| http.request(request) }
    end

    def otp_requested?(response)
      response.code == '401' && response.body.to_s.match?(/\botp\b/i)
    end

    def check!(response, gem)
      return if %w[200 201].include?(response.code)
      raise GemNotFound, "RubyGems has no gem named #{gem}." if response.code == '404'

      detail = response.body.to_s.strip.gsub(/\s+/, ' ')[0, 300]
      hint = ' The API key needs the configure_trusted_publishers scope, and its account must own the gem.' if %w[401 403].include?(response.code)
      raise "RubyGems refused the trusted publisher request (HTTP #{response.code}): #{detail}#{hint}"
    end
  end
end
