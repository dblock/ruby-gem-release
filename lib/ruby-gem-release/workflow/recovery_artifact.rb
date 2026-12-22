# frozen_string_literal: true

require 'digest'
require_relative '../github_api'
require_relative '../download'
require_relative '../download/zip'

module RubyGemRelease
  module Workflow
    # Downloads the recovery artifact that this attempt just uploaded, by the ID the
    # upload step returned, through GitHub's REST API. Before anything is published,
    # it checks that the artifact belongs to this run and attempt, matches its digest,
    # and holds the exact bytes of every retained file. The ID selects remote bytes to
    # check; it is not trusted as proof of a complete upload. GitHub can answer 404 for
    # a moment after an upload, so only "not found" is read again, a bounded number of times.
    class RecoveryArtifact
      FILES = %w[release.gem release.json release.bundle].freeze
      ASSETS = 'release-assets'
      READ_ATTEMPTS = 6
      READ_DELAY_SECONDS = 5

      def initialize(provider:, api: nil)
        @provider = provider
        @api = api || GitHubAPI.new(repository: repository)
      end

      def verify!(id:)
        id = checked_id(id)
        metadata = with_permission_hint { read_metadata(id) }
        check_metadata!(metadata, id)
        bytes = with_permission_hint { download(id).b }
        check_digest!(bytes, metadata)
        check_files!(entries(bytes))
        puts "Verified recovery artifact #{metadata.fetch('name')} before publication."
      end

      private

      def with_permission_hint
        yield
      rescue RuntimeError => e
        raise e unless e.message.include?('HTTP 403')

        raise "#{e.message}; reading the recovery artifact needs the actions: read permission"
      end

      def read_metadata(id, attempt: 1)
        metadata = @api.get("actions/artifacts/#{id}")
        return metadata unless attempt < READ_ATTEMPTS && metadata.nil?

        Kernel.sleep(READ_DELAY_SECONDS)
        read_metadata(id, attempt: attempt + 1)
      end

      def download(id, attempt: 1)
        @api.download("actions/artifacts/#{id}/zip", accept: 'application/vnd.github+json')
      rescue RuntimeError => e
        raise unless attempt < READ_ATTEMPTS && e.message.include?('HTTP 404')

        Kernel.sleep(READ_DELAY_SECONDS)
        download(id, attempt: attempt + 1)
      end

      def checked_id(id)
        raise 'Recovery artifact verification requires the uploaded artifact ID in RELEASE_ARTIFACT_ID' unless id.to_s.match?(/\A[1-9]\d*\z/)

        id.to_s
      end

      def check_metadata!(metadata, id)
        raise "Recovery artifact #{id} was not found" if metadata.nil?
        raise "Recovery artifact #{id} is not #{expected_name} of this run and attempt, or is expired or empty" unless expected?(metadata, id)
      end

      def expected?(metadata, id)
        return false unless metadata.is_a?(Hash)

        identity = [metadata['id'].to_s, metadata['name'], metadata.dig('workflow_run', 'id').to_s, metadata['expired']]
        identity == [id, expected_name, run_id, false] && metadata['size_in_bytes'].is_a?(Integer) && metadata['size_in_bytes'].positive?
      end

      def check_digest!(bytes, metadata)
        raise 'Recovery artifact download differs from its reported size' unless bytes.bytesize == metadata.fetch('size_in_bytes')

        digest = metadata['digest']
        return if digest.nil?
        raise 'Recovery artifact has an invalid digest' unless digest.is_a?(String) && digest.match?(/\Asha256:\h{64}\z/)
        raise 'Recovery artifact download differs from its digest' unless digest.delete_prefix('sha256:').casecmp?(Digest::SHA256.hexdigest(bytes))
      end

      def entries(bytes)
        files = {}
        Download::Zip.each_entry(bytes, limit: Float::INFINITY) do |entry|
          next if entry.directory
          raise "Recovery artifact contains a duplicate entry: #{entry.name}" if files.key?(entry.name)

          files[entry.name] = entry
        end
        files
      rescue ArgumentError => e
        raise "Recovery artifact is not a valid ZIP: #{e.message}"
      end

      # Every retained file must be in the artifact with the same bytes, and the artifact may hold no other release asset.
      def check_files!(files)
        retained = retained_files
        raise "No retained release files in #{directory}" if retained.empty?

        prefix = root(files, retained)
        retained.each { |relative| check_entry!(files["#{prefix}#{relative}"], relative) }
        check_no_other_assets!(files.keys, prefix, retained)
      end

      def check_no_other_assets!(names, prefix, retained)
        extra = names.select { |name| name.start_with?("#{prefix}#{ASSETS}/") } - retained.map { |relative| "#{prefix}#{relative}" }
        raise "Recovery artifact contains unexpected release assets: #{extra.join(', ')}" unless extra.empty?
      end

      def check_entry!(entry, relative)
        raise "Recovery artifact contains #{relative} that isn't a regular file" if Download::Zip.special?(entry)
        raise "Recovery artifact differs from the retained #{relative}" unless entry.data == File.binread(File.join(directory, relative))
      end

      def retained_files
        files = FILES.select { |name| File.file?(File.join(directory, name)) }
        assets = Dir.glob('**/*', File::FNM_DOTMATCH, base: File.join(directory, ASSETS)).select { |path| File.file?(File.join(directory, ASSETS, path)) }
        files + assets.sort.map { |path| "#{ASSETS}/#{path}" }
      end

      # The upload stores paths relative to the common ancestor of every uploaded path, which is the
      # temporary directory or, with extra `artifacts` paths, one of its parents.
      def root(files, retained)
        parts = File.expand_path(directory).split('/').reject(&:empty?)
        prefix = (0..parts.size).map { |count| parts.last(count).sum('') { |part| "#{part}/" } }.find do |candidate|
          retained.all? { |relative| files.key?("#{candidate}#{relative}") }
        end
        prefix || raise("Recovery artifact is missing the retained files: #{retained.join(', ')}")
      end

      def expected_name
        version = @provider.fetch('RELEASE_VERSION', '')
        raise 'Recovery artifact verification requires RELEASE_VERSION' if version.empty?

        "release-gem-#{version}-#{run_id}-#{run_attempt}"
      end

      def run_id
        numeric('GITHUB_RUN_ID')
      end

      def run_attempt
        numeric('GITHUB_RUN_ATTEMPT')
      end

      def numeric(name)
        value = @provider.fetch(name, '')
        raise "Recovery artifact verification requires #{name} from a GitHub Actions run" unless value.match?(/\A[1-9]\d*\z/)

        value
      end

      def repository
        value = @provider.fetch('GITHUB_REPOSITORY', '')
        raise 'Recovery artifact verification requires GITHUB_REPOSITORY as OWNER/REPO' unless %r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z}.match?(value)

        value
      end

      def directory
        @provider.directory
      end
    end
  end
end
