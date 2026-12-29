# frozen_string_literal: true

require 'open3'
require 'json'

module RubyGemRelease
  class GitHubAPI
    def initialize(repository: nil)
      @repository = repository || '{owner}/{repo}'
    end

    # The version selects the version of the GitHub API. Without it, the command-line tool or GitHub chooses one.
    def get(path, version: nil)
      header = version ? ['--header', "X-GitHub-Api-Version: #{version}"] : []
      output, error, status = Open3.capture3('gh', 'api', '--include', endpoint(path), *header)
      headers, body = output.split(/\r?\n\r?\n/, 2)
      code = headers.to_s[%r{\AHTTP/[\d.]+ (\d{3})}, 1]
      return if code == '404'
      raise "GitHub API request failed (HTTP #{code || 'unknown'}): #{error.strip}" unless status.success? && code == '200'

      JSON.parse(body)
    end

    # Returns the status code and the parsed body of any answer from GitHub, for errors that mean something to the caller.
    def lookup(path)
      output, error, = Open3.capture3('gh', 'api', '--include', endpoint(path))
      headers, body = output.split(/\r?\n\r?\n/, 2)
      code = headers.to_s[%r{\AHTTP/[\d.]+ (\d{3})}, 1]
      raise "GitHub API request failed (HTTP unknown): #{error.strip}" unless code

      [code, JSON.parse(body)]
    end

    # Sends parameters as a JSON body and returns the parsed response; any status but 200 and 201 raises.
    def post(path, parameters)
      output, error, status = Open3.capture3('gh', 'api', '--include', '--method', 'POST', '--input', '-', endpoint(path), stdin_data: JSON.generate(parameters))
      headers, body = output.split(/\r?\n\r?\n/, 2)
      code = headers.to_s[%r{\AHTTP/[\d.]+ (\d{3})}, 1]
      raise "GitHub API request failed (HTTP #{code || 'unknown'}): #{error.strip}" unless status.success? && %w[200 201].include?(code)

      JSON.parse(body)
    end

    # Returns every item of a list endpoint, following pages of 100. A 404 is an empty list, or with required: an error.
    def list(path, required: false, version: nil)
      (1..).each_with_object([]) do |page, items|
        batch = get("#{path}#{path.include?('?') ? '&' : '?'}per_page=100&page=#{page}", version: version)
        raise 'GitHub API request failed (HTTP 404)' if batch.nil? && required

        batch ||= []
        items.concat(batch)
        break items if batch.size < 100
      end
    end

    # Deletes a resource and returns :deleted, or :missing for one that is already gone: a 404, or a 422 for a reference
    # that does not exist. Any other 422, such as a ruleset that protects a tag, raises.
    def delete(path)
      output, error, status = Open3.capture3('gh', 'api', '--include', '--method', 'DELETE', endpoint(path))
      code = output.to_s[%r{\AHTTP/[\d.]+ (\d{3})}, 1]
      return :missing if code == '404' || (code == '422' && "#{output}#{error}".include?('Reference does not exist'))
      raise "GitHub API request failed (HTTP #{code || 'unknown'}): #{error.strip}" unless status.success? && code == '204'

      :deleted
    end

    # Returns the raw response body, following redirects; release assets need the octet-stream type.
    def download(path, accept: 'application/octet-stream')
      output, error, status = Open3.capture3('gh', 'api', endpoint(path), '--header', "Accept: #{accept}")
      raise "GitHub download failed: #{error.strip}" unless status.success?

      output
    end

    private

    # An empty path is the repository itself.
    def endpoint(path)
      "repos/#{@repository}/#{path}".delete_suffix('/')
    end
  end
end
