# frozen_string_literal: true

require 'uri'
require_relative '../../github_api'
require_relative '../../pull_request'

module RubyGemRelease
  module ReleaseHost
    class GitHub
      # Finds and opens release pull requests with the token of the job.
      class PullRequests
        ADVICE = {
          /not permitted to create/i => 'allow GitHub Actions to create pull requests in the Actions settings of the repository',
          /Resource not accessible|HTTP 404/i => 'grant pull-requests: write to the release job'
        }.freeze

        def initialize(repository:, api: GitHubAPI.new(repository: repository))
          raise ArgumentError, 'release pull requests need a repository: OWNER/REPO, or GITHUB_REPOSITORY' if repository.nil?

          @repository = repository
          @api = api
        end

        # The pull requests of a branch of this repository, newest first. A branch of a fork never counts.
        def from(branch)
          query = URI.encode_www_form(state: 'all', head: "#{@repository.split('/').first}:#{branch}", sort: 'created', direction: 'desc')
          request { @api.list("pulls?#{query}", required: true) }.select { |item| from_branch?(item, branch) }.map { |item| pull_request(item) }
        end

        def open(branch:, base:, title:, body:)
          pull_request(request { @api.post('pulls', { 'title' => title, 'body' => body, 'head' => branch, 'base' => base }) })
        end

        private

        def from_branch?(item, branch)
          head = item.fetch('head')
          head['ref'] == branch && head.dig('repo', 'full_name').to_s.casecmp?(@repository)
        end

        def pull_request(item)
          PullRequest.new(url: item.fetch('html_url'), state: item['merged_at'] ? :merged : item.fetch('state').to_sym, base: item.dig('base', 'ref'))
        end

        def request
          yield
        rescue RuntimeError => e
          _, advice = ADVICE.find { |pattern, _| pattern.match?(e.message) }
          raise advice ? "#{e.message}; #{advice}" : e.message
        end
      end
    end
  end
end
