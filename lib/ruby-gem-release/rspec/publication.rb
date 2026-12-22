# frozen_string_literal: true

require 'digest'
require 'fileutils'
require_relative '../publisher'

module RubyGemRelease
  module RSpec
    module Publication
      def publish!(release, package:)
        return if published?(release, package: package)
        raise @failure if @failure

        FileUtils.mkdir_p(@directory)
        FileUtils.cp(package.artifact(release), publication_path(release))
      end

      def published?(release, package:)
        path = publication_path(release)
        return false unless File.file?(path)
        raise 'Published checksum differs' unless Digest::SHA256.file(path).hexdigest == Digest::SHA256.file(package.artifact(release)).hexdigest

        true
      end

      private

      def publication_path(release)
        File.join(@directory, "#{release.version}.gem")
      end
    end

    class SimulatedRegistry < RubyGemRelease::Publisher
      include Publication

      def initialize(directory: ENV.fetch('RELEASE_DATA_DIR'), failure: nil)
        super()
        @directory = File.join(directory, 'registry')
        @failure = failure
      end
    end

    class SimulatedReleaseHost
      include Publication

      def initialize(directory: ENV.fetch('RELEASE_DATA_DIR'), failure: nil)
        @directory = File.join(directory, 'hosting')
        @failure = failure
      end

      # Copies configured release assets to hosting/assets/, accepting identical copies and rejecting different ones.
      def publish!(release, package:, assets: nil)
        copies = asset_copies(release, assets)
        super(release, package: package)
        copies.each do |path, hosted|
          FileUtils.mkdir_p(File.dirname(hosted))
          FileUtils.cp(path, hosted) unless File.file?(hosted)
        end
      end

      private

      def asset_copies(release, assets)
        copies = (assets ? assets.artifacts(release) : []).to_h { |path| [path, File.join(@directory, 'assets', File.basename(path))] }
        copies.each { |path, hosted| raise "Hosted asset differs: #{File.basename(path)}" if File.file?(hosted) && !FileUtils.identical?(path, hosted) }
      end
    end
  end
end
