# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/download/github'
require_relative '../../fixtures/loopback_server'

RSpec.describe RubyGemRelease::Download::GitHub do
  let(:server) { LoopbackServer.new }
  let(:environment) { { 'GH_TOKEN' => 'secret-token', 'GITHUB_REPOSITORY' => 'owner/gem', 'GITHUB_RUN_ID' => '42' } }
  let(:fetcher) { described_class.new(api_url: server.url, environment: environment, test_server: true) }
  let(:listing) { '/repos/owner/gem/actions/runs/42/artifacts?per_page=100&page=1' }

  after { server.stop }

  def artifact(id, name, bytes, **overrides)
    { 'id' => id, 'name' => name, 'size_in_bytes' => bytes.bytesize, 'expired' => false,
      'digest' => "sha256:#{Digest::SHA256.hexdigest(bytes)}", 'workflow_run' => { 'id' => 42 } }.merge(overrides)
  end

  def json(value)
    [200, { 'Content-Type' => 'application/json' }, JSON.generate(value)]
  end

  def authorizations(path)
    server.recorded.select { |request| request.path.start_with?(path) }.map { |request| request.headers['authorization'] }
  end

  it 'lists every page, downloads matches through signed storage without the token, and checks digests', :aggregate_failures do
    page = Array.new(100) { |index| artifact(index + 1, "other-#{index}", 'x') }
    server.route(listing, *json('artifacts' => page))
    server.route('/repos/owner/gem/actions/runs/42/artifacts?per_page=100&page=2', *json('artifacts' => [artifact(200, 'gems-java', 'java zip')]))
    server.route('/repos/owner/gem/actions/artifacts/200/zip', 302, { 'Location' => server.url('/signed/200?sig=1') })
    server.route('/signed/200?sig=1', 200, {}, 'java zip')
    expect(fetcher.artifacts { |name| name.start_with?('gems-') }).to eq([['gems-java', 'java zip']])
    requests = server.recorded
    expect(requests.select { |request| request.path.start_with?('/repos/') }.map { |request| request.headers['authorization'] }.uniq).to eq(['Bearer secret-token'])
    signed = requests.find { |request| request.path.start_with?('/signed/') }
    expect(signed.headers).not_to have_key('authorization')
  end

  it 'rejects artifacts of another run, expired, empty, duplicate, or with a different digest', :aggregate_failures do
    {
      [artifact(1, 'a', 'x', 'workflow_run' => { 'id' => 41 })] => /artifact of another run/,
      [artifact(1, 'a', 'x', 'expired' => true)] => /Artifact a has expired/,
      [artifact(1, 'a', '')] => /Artifact a is empty or too large/,
      [artifact(1, 'a', 'x'), artifact(2, 'a', 'x')] => /more than one artifact named a/
    }.each do |artifacts, message|
      server.route(listing, *json('artifacts' => artifacts))
      expect { fetcher.artifacts { true } }.to raise_error(message)
    end
    server.route(listing, *json('artifacts' => [artifact(1, 'a', 'expected')]))
    server.route('/repos/owner/gem/actions/artifacts/1/zip', 200, {}, 'tampered')
    expect { fetcher.artifacts { true } }.to raise_error(/artifact a differs from its digest/)
    server.route('/repos/owner/gem/actions/artifacts/1/zip', 200, {}, 'short')
    expect { fetcher.artifacts { true } }.to raise_error(/differs from its expected size/)
  end

  it 'skips non-matching expired or duplicate artifacts and requires a run only for artifacts', :aggregate_failures do
    server.route(listing, *json('artifacts' => [artifact(1, 'old', 'x', 'expired' => true), artifact(2, 'old', 'x')]))
    expect(fetcher.artifacts { |name| name == 'new' }).to eq([])
    expect { described_class.new(api_url: server.url, environment: environment.except('GITHUB_RUN_ID'), test_server: true).artifacts { true } }
      .to raise_error(/require a GitHub Actions run/)
    expect { described_class.new(api_url: server.url, environment: environment.except('GITHUB_REPOSITORY'), test_server: true).artifacts { true } }
      .to raise_error(/GITHUB_REPOSITORY/)
  end

  it 'downloads release assets by URL-encoded tag, paginated, as octet streams, following redirects without the token', :aggregate_failures do
    server.route('/repos/owner/gem/releases/tags/release%2F1.2.0', *json('id' => 9, 'tag_name' => 'release/1.2.0', 'draft' => false))
    assets = [{ 'id' => 5, 'name' => 'a.tar.gz', 'state' => 'uploaded', 'size' => 1, 'digest' => "sha256:#{Digest::SHA256.hexdigest('a')}" },
              { 'id' => 6, 'name' => 'b.zip', 'state' => 'uploaded', 'size' => 1 }]
    server.route('/repos/owner/gem/releases/9/assets?per_page=100&page=1', *json(assets))
    server.route('/repos/owner/gem/releases/assets/5', 302, { 'Location' => '/storage/5' })
    server.route('/storage/5', 200, {}, 'a')
    expect(fetcher.release_assets('release/1.2.0') { |name| name.end_with?('.tar.gz') }).to eq([['a.tar.gz', 'a']])
    requests = server.recorded
    asset = requests.find { |request| request.path == '/repos/owner/gem/releases/assets/5' }
    expect(asset.headers).to include('accept' => 'application/octet-stream', 'authorization' => 'Bearer secret-token')
    expect(requests.find { |request| request.path == '/storage/5' }.headers).not_to have_key('authorization')
  end

  it 'rejects missing, draft, and mismatched releases, incomplete assets, and digest mismatches', :aggregate_failures do
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/no published release v1/)
    server.route('/repos/owner/gem/releases/tags/v1', *json('id' => 9, 'tag_name' => 'v1', 'draft' => true))
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/other than the published v1/)
    server.route('/repos/owner/gem/releases/tags/v1', *json('id' => 9, 'tag_name' => 'v2', 'draft' => false))
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/other than the published v1/)
    server.route('/repos/owner/gem/releases/tags/v1', *json('id' => 9, 'tag_name' => 'v1', 'draft' => false))
    server.route('/repos/owner/gem/releases/9/assets?per_page=100&page=1', *json([{ 'id' => 5, 'name' => 'a', 'state' => 'starter', 'size' => 1 }]))
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/incomplete or too large/)
    server.route('/repos/owner/gem/releases/9/assets?per_page=100&page=1', *json([{ 'id' => 5, 'name' => 'a', 'state' => 'uploaded', 'size' => 1, 'digest' => "sha256:#{'0' * 64}" }]))
    server.route('/repos/owner/gem/releases/assets/5', 200, {}, 'a')
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/asset a of release v1 differs from its digest/)
    server.route('/repos/owner/gem/releases/9/assets?per_page=100&page=1', 500, {}, 'oops')
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/HTTP 500/)
    server.route('/repos/owner/gem/releases/9/assets?per_page=100&page=1', 200, {}, 'not json')
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/invalid JSON/)
    server.route('/repos/owner/gem/releases/9/assets?per_page=100&page=1', *json('assets' => []))
    expect { fetcher.release_assets('v1') { true } }.to raise_error(/Invalid GitHub listing/)
  end

  it 'downloads URLs without credentials and bounds redirects', :aggregate_failures do
    server.route('/file', 302, { 'Location' => '/file2' })
    server.route('/file2', 200, {}, 'content')
    expect(fetcher.url(server.url('/file'))).to eq('content')
    expect(server.recorded.map { |request| request.headers['authorization'] }).to all(be_nil)
    6.times { |index| server.route("/loop#{index}", 302, { 'Location' => "/loop#{index + 1}" }) }
    expect { fetcher.url(server.url('/loop0')) }.to raise_error(/exceeded the redirect limit/)
    server.route('/missing-location', 302, {})
    expect { fetcher.url(server.url('/missing-location')) }.to raise_error(/has no location/)
    server.route('/to-credentials', 302, { 'Location' => server.url('/x').sub('http://', 'http://user:pass@') })
    expect { fetcher.url(server.url('/to-credentials')) }.to raise_error(/not an allowed HTTPS URL/)
    expect { fetcher.url(server.url('/absent')) }.to raise_error(/HTTP 404/)
    server.route('/to-other-host', 302, { 'Location' => 'http://example.com/x' })
    expect { fetcher.url(server.url('/to-other-host')) }.to raise_error(/not an allowed HTTPS URL/)
    stub_const('RubyGemRelease::Download::LIMIT', 4)
    server.route('/large', 200, {}, 'too large')
    expect { fetcher.url(server.url('/large')) }.to raise_error(/exceeds the size limit/)
  end

  it 'allows only HTTPS outside the loopback test server and reports unreachable hosts', :aggregate_failures do
    production = described_class.new(api_url: server.url, environment: environment)
    expect { production.url(server.url('/file')) }.to raise_error(/not an allowed HTTPS URL/)
    expect { production.artifacts { true } }.to raise_error(/not an allowed HTTPS URL/)
    expect { fetcher.url('http://example.com/file') }.to raise_error(/not an allowed HTTPS URL/)
    closed = TCPServer.new('127.0.0.1', 0).tap(&:close).addr[1] rescue nil # rubocop:disable Style/RescueModifier
    expect { fetcher.url("http://127.0.0.1:#{closed || 1}/x") }.to raise_error(/request to 127.0.0.1 failed/)
  end

  it 'finds the token like gh and fails clearly without one', :aggregate_failures do
    server.route(listing, *json('artifacts' => []))
    described_class.new(api_url: server.url, environment: environment.except('GH_TOKEN').merge('GITHUB_TOKEN' => 'actions-token'), test_server: true).artifacts { true }
    expect(authorizations('/repos/')).to eq(['Bearer actions-token'])
    allow(Open3).to receive(:capture3).with('gh', 'auth', 'token', '--hostname', '127.0.0.1').and_return(["gh-token\n", '', instance_double(Process::Status, success?: true)])
    described_class.new(api_url: server.url, environment: environment.except('GH_TOKEN'), test_server: true).artifacts { true }
    expect(authorizations('/repos/')).to eq(['Bearer gh-token'])
    allow(Open3).to receive(:capture3).with('gh', 'auth', 'token', '--hostname', '127.0.0.1').and_raise(Errno::ENOENT)
    expect { described_class.new(api_url: server.url, environment: environment.except('GH_TOKEN'), test_server: true).artifacts { true } }
      .to raise_error(/require GH_TOKEN, GITHUB_TOKEN, or gh auth login/)
  end
end
