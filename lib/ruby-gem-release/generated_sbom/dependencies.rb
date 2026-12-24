# frozen_string_literal: true

require 'bundler'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # The locked gems that the released gems need at run time, directly or not.
    # The lockfile lists the released gems at their development version and the gems of every group,
    # so the walk starts from the runtime dependencies of the built gems.
    class Dependencies
      LOCKFILES = %w[Gemfile.lock gems.locked].freeze
      HINT = "Run bundle install, or #{ALTERNATIVE}".freeze

      def initialize(released, root:)
        @released = released
        @root = File.realpath(root)
      end

      # Each gem's name, version, licenses, and the names of its dependencies, ordered by name.
      def gems
        @released.group_by(&:name).merge(needed(@released)).map { |name, specs| describe(name, specs) }.sort_by { |gem| gem[:name] }
      end

      private

      # Adds the locked gems that these need, by name. A released gem is never looked up in the lockfile.
      def needed(specs, found = {})
        specs.flat_map { |spec| runtime(spec) }.each do |dependency|
          next if @released.any? { |spec| spec.name == dependency.name }

          variants = locked(dependency)
          next if found.key?(dependency.name)

          found[dependency.name] = variants
          needed(variants, found)
        end
        found
      end

      # The variants of one gem for several platforms are one entry, with the dependencies of them all.
      def describe(name, specs)
        version = specs.first.version.to_s
        { name: name, version: version, licenses: licenses(specs.first), dependencies: specs.flat_map { |spec| runtime(spec) }.map(&:name).uniq.sort }
      end

      def runtime(spec)
        spec.dependencies.select { |dependency| dependency.type == :runtime }
      end

      # The lockfile holds no licenses. Those of the installed gems would depend on the machine, since a gem
      # for another platform is not installed, so only the released gems have licenses.
      def licenses(spec)
        spec.is_a?(Gem::Specification) ? spec.licenses : []
      end

      def locked(dependency)
        specs = lockfile.fetch(dependency.name) { raise "#{lockfile_name} does not list #{dependency.name}, which the released gems need. #{HINT}" }
        return specs if specs.all? { |spec| dependency.requirement.satisfied_by?(spec.version) }

        raise "#{lockfile_name} lists #{dependency.name} #{specs.first.version}, but the released gems need #{dependency.requirement}. #{HINT}"
      end

      def lockfile
        @lockfile ||= begin
          # Bundler lists itself apart from the gems.
          parser = Bundler::LockfileParser.new(File.read(lockfile_path))
          bundler = parser.bundler_version && Bundler::LazySpecification.new('bundler', parser.bundler_version, Gem::Platform::RUBY)
          [*parser.specs, *bundler].group_by(&:name)
        end
      end

      def lockfile_name
        lockfile_path.delete_prefix("#{@root}/")
      end

      # The lockfile that Bundler uses can belong to another Gemfile of the repository, but never to another project.
      def lockfile_path
        @lockfile_path ||= [bundler_lockfile, *LOCKFILES.map { |name| File.join(@root, name) }].compact.find { |path| File.file?(path) } ||
                           raise("The generated SBOM takes its versions from Gemfile.lock, which is missing. #{HINT}")
      end

      def bundler_lockfile
        path = Bundler.default_lockfile
        path = File.join(File.realpath(path.dirname), path.basename)
        path if path.start_with?("#{@root}/")
      rescue Bundler::GemfileNotFound, SystemCallError
        nil
      end
    end
  end
end
