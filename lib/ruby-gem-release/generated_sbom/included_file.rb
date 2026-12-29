# frozen_string_literal: true

require 'json'
require_relative 'included_components'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # A CycloneDX file of the project, whose components and dependencies a generated SBOM lists too.
    class IncludedFile
      # Earlier versions allow unknown fields, which are not valid in the generated document.
      VERSIONS = %w[1.4 1.5 1.6].freeze
      # Anything else would be missing from the generated document. Annotations are comments, and those of some tools
      # have the current time.
      FIELDS = %w[$schema bomFormat specVersion serialNumber version metadata annotations components dependencies].freeze
      REPEATED = 'an object in it has a name twice'
      # A JSON object that refuses a name it already has. Versions of the json gem that do not use it find such a name
      # themselves.
      class UniqueNames < Hash
        def []=(name, value)
          raise InvalidFile, REPEATED if key?(name)

          super
        end
      end
      private_constant :VERSIONS, :FIELDS, :REPEATED, :UniqueNames

      # The references of the components that the release depends on.
      attr_reader :references, :components, :dependencies

      def initialize(path, root:)
        read(File.join(root, path), File.basename(path))
      rescue InvalidFile => e
        raise "Cannot include #{path} in the generated SBOM: #{e.message}."
      end

      private

      def read(path, name)
        document = parse(path)
        check!(document)
        # The rest of the metadata describes the file, and most tools change it with each run.
        metadata = document['metadata'] || {}
        raise InvalidFile, 'its metadata is not an object' unless metadata.is_a?(Hash)

        main = metadata['component']
        included = IncludedComponents.new(listed(document, main), file: name)
        @components = included.components
        # Without a main component, nothing says which of them the others belong to.
        @references = (main ? @components.first(1) : @components).map { |component| component['bom-ref'] }
        @dependencies = read_dependencies(document, included)
      end

      def parse(path)
        raise InvalidFile, 'it is larger than 16 MiB' if File.size(path) > Sbom::LIMIT

        text = File.binread(path).force_encoding(Encoding::UTF_8)
        raise InvalidFile, 'it is not JSON' unless text.valid_encoding?

        JSON.parse(text, object_class: UniqueNames, allow_duplicate_key: false)
      rescue JSON::ParserError => e
        raise InvalidFile, e.message.start_with?('duplicate key') ? REPEATED : 'it is not JSON'
      end

      def check!(document)
        format, version = document.values_at('bomFormat', 'specVersion') if document.is_a?(Hash)
        raise InvalidFile, "it must be CycloneDX JSON of a version from 1.4 to 1.6, and its specVersion is #{version ? show(version) : 'missing'}" unless format == 'CycloneDX' && VERSIONS.include?(version)

        other = (document.keys - FIELDS).find { |name| ![nil, [], {}].include?(document[name]) }
        raise InvalidFile, "it has #{show(other)}, and the library includes only components and their dependencies" if other
      end

      def show(value)
        IncludedComponents.show(value)
      end

      def listed(document, main)
        components = list(document, 'components').each_with_index.map { |component, index| ["/components/#{index}", component] }
        components.unshift(['/metadata/component', main]) if main
        raise InvalidFile, 'it lists no components' if components.empty?

        components
      end

      # A component can have several entries.
      def read_dependencies(document, included)
        entries = list(document, 'dependencies').map { |entry| resolve(entry, included) }.group_by(&:first)
        entries.sort.map { |reference, same| { 'ref' => reference, 'dependsOn' => same.flat_map(&:last).uniq.sort } }
      end

      # The new references of a component and of those that it depends on.
      def resolve(entry, included)
        raise InvalidFile, 'it has a dependency that is not an object' unless entry.is_a?(Hash)
        raise InvalidFile, IncludedComponents::CRYPTOGRAPHY unless list(entry, 'provides').empty?

        other = (entry.keys - %w[ref dependsOn provides]).first
        raise InvalidFile, "a dependency has #{show(other)}, which CycloneDX does not have" if other

        [included.resolve(entry['ref']), list(entry, 'dependsOn').map { |reference| included.resolve(reference) }]
      end

      def list(object, name)
        value = object[name] || []
        raise InvalidFile, "its #{name} are not a list" unless value.is_a?(Array)

        value
      end
    end
  end
end
