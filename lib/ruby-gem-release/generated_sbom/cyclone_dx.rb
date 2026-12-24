# frozen_string_literal: true

require 'digest'
require 'json'
require 'rubygems/package'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # The CycloneDX document of the built gems, written by `bundler-sbom`.
    # The generator names the document after a directory at version 0.0.0, at the current time and with a random
    # serial number. This puts the first gem in its place and derives the time and serial number from the release.
    class CycloneDX
      def initialize(paths, root:)
        @released = paths.map { |path| Gem::Package.new(path).spec }
        @root = root
      end

      def generate
        document = describe(@released.first.name)
        document['metadata']['timestamp'] = Time.at(Integer(source_date_epoch, 10)).utc.strftime('%Y-%m-%dT%H:%M:%SZ')
        document['serialNumber'] = serial_number(document)
        "#{JSON.pretty_generate(document)}\n"
      end

      private

      # Replaces the generator's placeholder with the component of the first gem.
      def describe(name)
        document = generator.generate(Dependencies.new(@released, root: @root).gems, name).to_hash
        subject, others = document['components'].partition { |component| component['name'] == name }
        document['dependencies'].reject! { |entry| entry['ref'] == name }
        document['metadata']['component'] = subject.first
        document.merge('components' => others)
      end

      # Loaded only here, so other releases do not need it.
      def generator
        require 'bundler/sbom/version'
        require 'bundler/sbom/generator'
        Bundler::Sbom::CycloneDX
      rescue LoadError => e
        raise "The generated SBOM needs the bundler-sbom gem, which did not load: #{e.message}. Run bundle install."
      end

      # A version 8 UUID of the rest of the document.
      def serial_number(document)
        bytes = Digest::SHA256.digest(JSON.generate(document.except('serialNumber'))).bytes.first(16)
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        "urn:uuid:#{bytes.pack('C*').unpack('H8H4H4H4H12').join('-')}"
      end

      # The captured source commit time, with the same fallback as the gem build.
      def source_date_epoch
        value = ENV.fetch('SOURCE_DATE_EPOCH', '').strip
        value.empty? ? '315619200' : value
      end
    end
  end
end
