# frozen_string_literal: true

require 'fileutils'
require 'json'

module RubyGemRelease
  module RSpec
    # Local stand-in for GitHub's generate-notes API. It answers every request with the given body,
    # records each request under RELEASE_DATA_DIR, and never uses the network.
    class ReleaseNotesAPI
      def initialize(body:, directory: ENV.fetch('RELEASE_DATA_DIR'), failure: nil)
        @body = body
        @path = File.join(directory, 'release-notes', 'requests.jsonl')
        @failure = failure
      end

      def post(path, parameters)
        FileUtils.mkdir_p(File.dirname(@path))
        File.open(@path, 'a') { |file| file.puts JSON.generate('path' => path, 'parameters' => parameters) }
        raise @failure if @failure

        { 'body' => @body }
      end

      def requests
        File.file?(@path) ? File.readlines(@path).map { |line| JSON.parse(line) } : []
      end
    end
  end
end
