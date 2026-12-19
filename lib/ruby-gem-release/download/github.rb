# frozen_string_literal: true

require 'digest'
require 'erb'
require 'ipaddr'
require 'json'
require 'net/http'
require 'open3'
require 'uri'
require_relative '../download'

module RubyGemRelease
  class Download
    # Fetches artifacts of the current GitHub Actions run, assets of this repository's
    # published releases, and public HTTPS files. GitHub requests send the token found
    # the way `gh` finds it: `GH_TOKEN`, then `GITHUB_TOKEN`, then its login.
    # Redirects to signed storage, and URL downloads, never receive a credential.
    class GitHub
      REDIRECTS = 5
      PAGES = 100
      Response = Data.define(:code, :location, :body)

      def initialize(repository: nil, run_id: nil, api_url: nil, environment: ENV, test_server: false)
        @environment = environment
        @repository = repository
        @run_id = run_id
        @api = URI(api_url || environment.fetch('GITHUB_API_URL', 'https://api.github.com'))
        @test_server = test_server
      end

      # Yields each artifact name; returns [name, ZIP bytes] for every artifact of the run whose name the block accepts.
      def artifacts(&)
        select_artifacts(run_id, &).map do |artifact|
          bytes = download(api_uri("repos/#{repository}/actions/artifacts/#{artifact.fetch('id')}/zip"), size: artifact.fetch('size_in_bytes'))
          check_digest!(bytes, artifact['digest'], "artifact #{artifact.fetch('name')}")
          [artifact.fetch('name'), bytes]
        end
      end

      # Yields each asset name of the published release with this tag; returns [name, bytes] for every accepted asset.
      def release_assets(tag, &matches)
        assets = paged("repos/#{repository}/releases/#{published_release(tag)}/assets")
        assets.select { |asset| matches.call(asset.fetch('name')) }.map { |asset| fetch_asset(tag, asset) }
      end

      # The file at an HTTPS URL, without credentials.
      def url(location)
        download(URI(location), credentials: false)
      end

      private

      def published_release(tag)
        hosted = get_json(api_uri("repos/#{repository}/releases/tags/#{ERB::Util.url_encode(tag)}"), missing: "This repository has no published release #{tag}")
        valid = hosted.is_a?(Hash) && hosted['tag_name'] == tag && hosted['draft'] == false && hosted['id'].is_a?(Integer)
        raise "GitHub returned a release other than the published #{tag}" unless valid

        hosted.fetch('id')
      end

      def select_artifacts(run, &matches)
        names = []
        paged("repos/#{repository}/actions/runs/#{run}/artifacts", key: 'artifacts').select do |artifact|
          raise 'GitHub listed an artifact of another run' unless artifact.dig('workflow_run', 'id').to_s == run.to_s
          next false unless matches.call(artifact.fetch('name'))

          check_artifact!(artifact, names)
        end
      end

      def check_artifact!(artifact, names)
        name = artifact.fetch('name')
        raise "Artifact #{name} has expired" if artifact['expired']
        raise "Artifact #{name} is empty or too large" unless artifact['size_in_bytes'].is_a?(Integer) && artifact['size_in_bytes'].between?(1, LIMIT)
        raise "This run has more than one artifact named #{name}" if names.include?(name)

        names << name
      end

      def fetch_asset(tag, asset)
        name = asset.fetch('name')
        raise "Asset #{name} of release #{tag} is incomplete or too large" unless asset['state'] == 'uploaded' && asset['size'].is_a?(Integer) && asset['size'] <= LIMIT

        bytes = download(api_uri("repos/#{repository}/releases/assets/#{asset.fetch('id')}"), size: asset['size'], accept: 'application/octet-stream')
        check_digest!(bytes, asset['digest'], "asset #{name} of release #{tag}")
        [name, bytes]
      end

      def check_digest!(bytes, digest, label)
        return if digest.nil?
        raise "GitHub #{label} has an invalid digest" unless digest.is_a?(String) && digest.match?(/\Asha256:\h{64}\z/)
        raise "GitHub #{label} differs from its digest" unless digest.delete_prefix('sha256:').casecmp?(Digest::SHA256.hexdigest(bytes))
      end

      def paged(path, key: nil)
        (1..PAGES).each_with_object([]) do |page, items|
          listed = get_json(api_uri(path, per_page: 100, page: page))
          listed = listed[key] if key && listed.is_a?(Hash)
          raise "Invalid GitHub listing for #{path}" unless listed.is_a?(Array) && listed.all?(Hash)

          items.concat(listed)
          return items if listed.size < 100
        end
        raise "GitHub listing for #{path} exceeded #{PAGES} pages"
      end

      def get_json(uri, missing: nil)
        response = request(uri, credentials: true)
        raise missing if missing && response.code == '404'
        raise "GitHub API request failed (HTTP #{response.code}): #{uri.path}" unless response.code == '200'

        JSON.parse(response.body)
      rescue JSON::ParserError
        raise "GitHub API returned invalid JSON: #{uri.path}"
      end

      # Sends the token only to the API; follows redirects manually and never forwards it.
      def download(uri, size: nil, accept: nil, credentials: true)
        (REDIRECTS + 1).times do
          response = request(uri, credentials: credentials, accept: accept, limit: LIMIT)
          return checked_body(uri, response, size) unless response.code.start_with?('3')

          uri = redirect(uri, response.location)
          credentials = false
        end
        raise "Download from #{uri.host} exceeded the redirect limit"
      end

      def checked_body(uri, response, size)
        raise "Download from #{uri.host} failed with HTTP #{response.code}" unless response.code == '200'
        raise "Download from #{uri.host} differs from its expected size" if size && response.body.bytesize != size

        response.body
      end

      def redirect(uri, location)
        raise "Download redirect from #{uri.host} has no location" if location.to_s.empty?

        target = uri.merge(location)
        raise "Download redirect from #{uri.host} is not an allowed HTTPS URL" unless allowed?(target) && target.userinfo.nil?

        target
      rescue URI::Error
        raise "Download redirect from #{uri.host} is invalid"
      end

      def allowed?(uri)
        return uri.is_a?(URI::HTTPS) unless @test_server

        uri.is_a?(URI::HTTP) && IPAddr.new(uri.hostname).loopback?
      rescue IPAddr::Error
        false
      end

      def request(uri, credentials:, accept: nil, limit: 16 * 1024 * 1024)
        raise "Download location #{uri.host} is not an allowed HTTPS URL" unless allowed?(uri)

        get = Net::HTTP::Get.new(uri)
        get['User-Agent'] = 'ruby-gem-release'
        get['Accept'] = accept || 'application/vnd.github+json'
        if credentials
          get['Authorization'] = "Bearer #{token}"
          get['X-GitHub-Api-Version'] = '2022-11-28'
        end
        perform(uri, get, limit)
      end

      def perform(uri, get, limit)
        Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 10, read_timeout: 120, max_retries: 0) do |http|
          body = +''.b
          response = http.request(get) { |received| read_limited(uri, received, body, limit) }
          Response.new(code: response.code, location: response['location'], body: body)
        end
      rescue SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError => e
        raise "Download request to #{uri.host} failed: #{e.class}"
      end

      def read_limited(uri, response, body, limit)
        response.read_body { |chunk| raise "Download from #{uri.host} exceeds the size limit" if (body << chunk).bytesize > limit }
      end

      def api_uri(path, **query)
        uri = URI.join("#{@api.to_s.chomp('/')}/", path)
        uri.query = URI.encode_www_form(query) unless query.empty?
        uri
      end

      def repository
        value = @repository || @environment.fetch('GITHUB_REPOSITORY', '')
        raise 'Release and artifact downloads require GITHUB_REPOSITORY as OWNER/REPO' unless %r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z}.match?(value)

        value
      end

      def run_id
        value = (@run_id || @environment.fetch('GITHUB_RUN_ID', '')).to_s
        raise 'Artifact downloads require a GitHub Actions run: GITHUB_RUN_ID is not set' unless value.match?(/\A[1-9]\d*\z/)

        value
      end

      def token
        @token ||= begin
          value = %w[GH_TOKEN GITHUB_TOKEN].map { |key| @environment.fetch(key, '') }.find { |candidate| !candidate.empty? } || gh_token
          raise 'GitHub downloads require GH_TOKEN, GITHUB_TOKEN, or gh auth login' if value.to_s.empty?

          value
        end
      end

      # The host whose `gh` login matches the API host.
      def gh_host
        @api.host == 'api.github.com' ? 'github.com' : @api.host
      end

      def gh_token
        output, _error, status = Open3.capture3('gh', 'auth', 'token', '--hostname', gh_host)
        output.strip if status.success?
      rescue SystemCallError
        nil
      end
    end
  end
end
