# frozen_string_literal: true

require_relative 'error'
require_relative 'system_files'

module RubyGemRelease
  class ContainerTarget
    # The operating system of a container image, with the packages that its `apk` or `dpkg` database lists.
    # The version is nil for a rolling release. An operating system whose packages cannot be read is an
    # error, never a shorter list.
    OperatingSystem = Data.define(:id, :version, :packages) do
      # The operating system, or nil for an image without one, such as `FROM scratch`. The name is that of the image file.
      def self.read(image, name)
        OperatingSystemReader.new(image, name).read
      end
    end

    # The type is that of the package URL, `apk` or `deb`. The source package is there only if its name or
    # version differs. Vulnerability databases often list only that one.
    SystemPackage = Data.define(:type, :name, :version, :architecture, :source, :license)

    # Reads the text databases of `apk` (Alpine) and `dpkg` (Debian, Ubuntu).
    class OperatingSystemReader
      REMOVED_STATES = %w[not-installed config-files].freeze

      def initialize(image, name)
        @image = image
        @name = name
      end

      def read
        platform = @image.platform['os']
        unsupported!("it is a #{platform} image") unless platform == 'linux'
        @files = SystemFiles.read(@image, @name)
        return if @files.empty?

        check_readable!
        describe(os_release)
      end

      private

      def describe(release)
        id = value(release, 'ID') || unsupported!('its os-release file has no ID')
        packages = databases.flat_map { |path, contents| packages(path, contents) }
        unsupported!("it is based on #{id} and has no apk or dpkg packages") if packages.empty?
        OperatingSystem.new(id: id, version: value(release, 'VERSION_ID'), packages: packages)
      end

      def unsupported!(reason)
        raise Error, "#{@name}: the operating system packages of the image cannot be listed, because #{reason}. " \
                     'Set sbom to the path of an SBOM that your project builds.'
      end

      # Old systems have such a database and no `os-release` file, so this comes first.
      def check_readable!
        path = @files.keys.find { |file| SystemFiles.unreadable?(file) }
        unsupported!("the library cannot read #{path}") if path
      end

      def os_release
        contents, shared = @files.values_at(*SystemFiles::OS_RELEASE)
        contents = shared if contents.nil? || contents == SystemFiles::Link.new(target: SystemFiles::OS_RELEASE.last)
        unsupported!('it has no readable os-release file') unless contents.is_a?(String)
        contents.lines.map(&:strip).select { |line| line.include?('=') }.to_h do |line|
          key, value = line.split('=', 2)
          [key, value.gsub(/\A["']+|["']+\z/, '')]
        end
      end

      def value(fields, key)
        fields[key] unless fields[key].to_s.empty?
      end

      def databases
        @files.except(*SystemFiles::OS_RELEASE).sort
      end

      def packages(path, contents)
        unsupported!("#{path} is a link") if contents.is_a?(SystemFiles::Link)
        SystemFiles::APK.include?(path) ? apk(path, contents) : dpkg(path, contents)
      end

      def apk(path, contents)
        records(path, contents).map do |fields|
          name, version, architecture = required(path, fields, 'P', 'V', 'A')
          # The source has the version of the package.
          source = value(fields, 'o') unless fields['o'] == name
          SystemPackage.new(type: 'apk', name: name, version: version, architecture: architecture, source: source, license: value(fields, 'L'))
        end
      end

      # Leaves out the packages that were removed and left only their configuration. Images without a package manager have no status.
      def dpkg(path, contents)
        installed = records(path, contents).reject { |fields| REMOVED_STATES.include?(fields['Status'].to_s.split.last) }
        installed.map do |fields|
          name, version, architecture = required(path, fields, 'Package', 'Version', 'Architecture')
          SystemPackage.new(type: 'deb', name: name, version: version, architecture: architecture, source: dpkg_source(fields, name), license: nil)
        end
      end

      # The version is there only if it differs, as in `source (1.0)`.
      def dpkg_source(fields, name)
        source = value(fields, 'Source')
        source&.match(/\A(\S+) \((.+)\)\z/) { |match| return "#{match[1]}@#{match[2]}" }
        source unless source == name
      end

      # The fields of each package, with an empty line between packages. Lines that continue a field start with a space.
      # `apk` repeats some fields for the files of a package, but none of those read here.
      def records(path, contents)
        contents.split(/^[ \t\r]*\n/).reject { |record| record.strip.empty? }.map do |record|
          fields = record.lines.grep(/\A[^\s:][^:]*:/).reverse.to_h { |line| line.split(':', 2).map(&:strip) }
          fields.empty? ? unsupported!("#{path} is damaged") : fields
        end
      end

      def required(path, fields, *names)
        names.map { |name| value(fields, name) || unsupported!("a package in #{path} has no #{name} field") }
      end
    end
  end
end
