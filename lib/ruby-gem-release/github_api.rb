# frozen_string_literal: true

require 'open3'
require 'json'

module RubyGemRelease
  class GitHubAPI
    def initialize(repository: nil)
      @repository = repository || '{owner}/{repo}'
    end

    def get(path)
      output, error, status = Open3.capture3('gh', 'api', '--include', endpoint(path))
      headers, body = output.split(/\r?\n\r?\n/, 2)
      code = headers.to_s[%r{\AHTTP/[\d.]+ (\d{3})}, 1]
      return if code == '404'
      raise "GitHub API request failed (HTTP #{code || 'unknown'}): #{error.strip}" unless status.success? && code == '200'

      JSON.parse(body)
    end

    # Sends parameters as a JSON body and returns the parsed response; any status but 200 raises.
    def post(path, parameters)
      output, error, status = Open3.capture3('gh', 'api', '--include', '--method', 'POST', '--input', '-', endpoint(path), stdin_data: JSON.generate(parameters))
      headers, body = output.split(/\r?\n\r?\n/, 2)
      code = headers.to_s[%r{\AHTTP/[\d.]+ (\d{3})}, 1]
      raise "GitHub API request failed (HTTP #{code || 'unknown'}): #{error.strip}" unless status.success? && code == '200'

      JSON.parse(body)
    end

    # Returns the raw response body, following redirects; release assets need the octet-stream type.
    def download(path, accept: 'application/octet-stream')
      output, error, status = Open3.capture3('gh', 'api', endpoint(path), '--header', "Accept: #{accept}")
      raise "GitHub download failed: #{error.strip}" unless status.success?

      output
    end

    private

    def endpoint(path)
      "repos/#{@repository}/#{path}"
    end
  end
end
