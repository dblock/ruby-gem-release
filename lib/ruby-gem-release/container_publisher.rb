# frozen_string_literal: true

require_relative 'container_target'

module RubyGemRelease
  # The container repositories of a release. Registries are independent: a failure in one does
  # not stop the others, and the error names each that failed, so a rerun completes what is missing.
  class ContainerPublisher
    def initialize(containers)
      raise ArgumentError, 'containers must be a nonempty array of RubyGemRelease::ContainerTarget objects.' unless containers?(containers)

      names = containers.map { |container| [container.registry.downcase, container.repository] }
      duplicate = names.tally.find { |_, count| count > 1 }
      raise ArgumentError, "containers lists #{duplicate.first.join('/')} twice." if duplicate

      @containers = containers.dup.freeze
    end

    # Reads every image and, for a stable version, each repository, without writing.
    def check!(release, files, provider:)
      each_publication(release, files, provider, 'check') { |publication, _| publication.check! }
    end

    def publish!(release, files, provider:, output: $stdout)
      each_publication(release, files, provider, 'publication') do |publication, container|
        tags = publication.publish!
        output.puts(tags.empty? ? "#{release.version} takes no image tags, so #{container.name} gets no image." : "#{container.name} holds #{tags.join(', ')}.")
      end
    end

    # The index digest each repository will hold, by its name, computed from the retained images
    # without connecting. A prerelease publishes no image, so it has none.
    def digests(release, files)
      return {} unless ContainerTarget::Tags.stable?(release.version)

      images = read_images
      attempt('digest') { |container| [container.name, ContainerTarget::Archive.index(images.call(container, files)).digest.delete_prefix('sha256:')] }.to_h
    end

    # The repository name, file name, and ContainerTarget::Archive::Image of every image among the files.
    # A prerelease publishes no image, but its image files are release assets too.
    def images(files)
      images = read_images
      @containers.flat_map do |container|
        names = container.select(files).map { |path| File.basename(path) }
        names.zip(images.call(container, files)).map { |name, image| [container.name, name, image] }
      end
    end

    # Checks registry logins and read access before the images are built.
    def preflight(version, provider:)
      return ["Skipped container registries: #{version} takes no image tags."] if version && !ContainerTarget::Tags.stable?(version)

      attempt('check') { |container| describe(container, container.connect(provider).tags, version) }
    end

    private

    def containers?(containers)
      containers.is_a?(Array) && !containers.empty? && containers.all?(ContainerTarget)
    end

    def describe(container, tags, version)
      return "Read #{container.name}, which already holds #{version}. Publication keeps it only for the same images." if tags.include?(version)

      "Read #{container.name}."
    end

    def each_publication(release, files, provider, operation)
      images = read_images
      attempt(operation) do |container|
        selected = images.call(container, files)
        repository = ContainerTarget::Tags.stable?(release.version) ? container.connect(provider) : nil
        yield ContainerTarget::Publication.new(repository: repository, images: selected, version: release.version), container
      end
    end

    # Reads the images of a container, each archive once however many repositories take it.
    def read_images
      images = {}
      ->(container, files) { container.select(files).map { |path| images[path] ||= ContainerTarget::Archive.read(path) } }
    end

    def attempt(operation)
      failures = []
      results = @containers.map do |container|
        yield container
      rescue StandardError => e
        failures << "#{container.name}: #{e.message}"
      end
      return results if failures.empty?

      raise ContainerTarget::Error, "Container #{operation} failed for #{failures.size} of #{@containers.size} registries. " \
                                    "Read each registry before retrying. #{failures.join(' ')}"
    end
  end
end
