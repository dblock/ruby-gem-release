# frozen_string_literal: true

require 'fileutils'
require 'json'
require_relative '../download/zip'

module RubyGemRelease
  module RSpec
    # Local stand-in for the GitHub and web sources of downloads. Pass it as the
    # `fetcher:` of `RubyGemRelease::Downloads`. It serves artifacts, release assets,
    # and URLs from memory, records each request under RELEASE_DATA_DIR, and never
    # uses the network.
    class DownloadSource
      # Artifacts map names to the files of their ZIP, or to raw ZIP bytes; releases map tags to asset names and contents; URLs map to contents.
      def initialize(artifacts: {}, releases: {}, urls: {}, directory: ENV.fetch('RELEASE_DATA_DIR'))
        @artifacts = artifacts
        @releases = releases
        @urls = urls
        @path = File.join(directory, 'downloads', 'requests.jsonl')
      end

      def artifacts(&matches)
        record('artifacts')
        @artifacts.select { |name, _files| matches.call(name) }.map { |name, files| [name, files.is_a?(String) ? files : Download::Zip.write(files)] }
      end

      def release_assets(tag, &matches)
        record('release', tag)
        raise "This repository has no published release #{tag}" unless @releases.key?(tag)

        @releases.fetch(tag).select { |name, _content| matches.call(name) }.to_a
      end

      def url(location)
        record('url', location)
        @urls.fetch(location) { raise "Download from #{location} failed with HTTP 404" }
      end

      def requests
        File.file?(@path) ? File.readlines(@path).map { |line| JSON.parse(line) } : []
      end

      private

      def record(*request)
        FileUtils.mkdir_p(File.dirname(@path))
        File.open(@path, 'a') { |file| file.puts JSON.generate(request) }
      end
    end
  end
end
