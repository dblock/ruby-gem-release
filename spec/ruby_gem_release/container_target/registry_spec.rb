# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/container_target'
require_relative '../../fixtures/fake_registry_server'
require_relative '../../fixtures/image_archive'
require 'tmpdir'

RSpec.describe RubyGemRelease::ContainerTarget::Registry do
  let(:server) { FakeRegistryServer.new }
  let(:credentials) { RubyGemRelease::ContainerTarget::Credentials.new('robot', 'secret') }
  let(:basic) { "Basic #{['robot:secret'].pack('m0')}" }
  let(:registry) { described_class.new(origin: server.origin, repository: 'acme/widget', credentials: credentials) }
  let(:images) do
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'image')
      File.binwrite(path, ImageArchive.docker('amd64', 'one'))
      [RubyGemRelease::ContainerTarget::Archive.read(path)]
    end
  end

  after { server.close }

  def publish(version = '1.0.0')
    RubyGemRelease::ContainerTarget::Publication.new(repository: registry, images: images, version: version).publish!
  end

  def token_requests
    server.requests.select { |request| request.path == '/token' }
  end

  it 'logs in once, sends the password only to the token realm, and then only reads on a rerun', :aggregate_failures do
    expect(publish).to eq(%w[1.0.0 1.0 latest])
    expect(token_requests.map(&:query)).to eq([{ 'service' => 'fake', 'scope' => 'repository:acme/widget:pull,push' }])
    expect(token_requests.first.headers['authorization']).to eq(basic)
    others = server.requests - token_requests
    expect(others.map { |request| request.headers['authorization'] }.uniq).to eq([nil, 'Bearer registry-token'])
    expect(server.blobs.size).to eq(2)

    server.requests.clear
    publish
    expect(server.writes).to be_empty
  end

  it 'logs in without credentials when it has none' do
    described_class.new(origin: server.origin, repository: 'acme/widget').tags
    expect(token_requests.first.headers['authorization']).to be_nil
  end

  it 'logs in again when the token expires', :aggregate_failures do
    registry.tags
    server.token = 'second-token'
    registry.tags
    expect(token_requests.size).to eq(2)
  end

  it 'answers a Basic challenge, and requires credentials for it', :aggregate_failures do
    server.challenge = :basic
    expect(publish).to eq(%w[1.0.0 1.0 latest])
    expect(token_requests).to be_empty
    expect { described_class.new(origin: server.origin, repository: 'acme/widget').tags }.to raise_error(/requires credentials/)
  end

  it 'follows every page of the tag list and keeps a query in the upload location', :aggregate_failures do
    server.paginate = true
    server.location_query = true
    publish('1.0.0')
    expect(registry.tags).to eq(%w[1.0 1.0.0 latest])
  end

  it 'fails on a tag listing error rather than treating it as empty' do
    server.fail_tags = true
    expect { registry.tags }.to raise_error(/tag listing failed with HTTP 500\./)
  end

  it 'refuses an upload location on another origin before sending anything there' do
    server.foreign_location = true
    expect { publish }.to raise_error(/location on another origin/)
  end

  it 'follows no redirect, and takes a redirected blob as present', :aggregate_failures do
    server.redirect = true
    expect { registry.tags }.to raise_error(/HTTP 307/)
    expect(registry.blob?("sha256:#{'0' * 64}")).to be(true)
    expect(server.requests.map(&:path)).not_to include('/elsewhere')
  end

  it 'reads a next link with other parameters, and fails rather than returning part of the list', :aggregate_failures do
    server.manifests['1.0.0'] = '{}'
    server.link = '</v2/acme/widget/tags/list?page=1>; type="a"; rel="next"'
    registry.tags
    expect(server.requests.last.query).to eq('page' => '1')
    server.link = 'garbage; rel="next"'
    expect { registry.tags }.to raise_error(/link is invalid/)
    server.link = '</v2/acme/widget/missing>; rel="next"'
    expect { registry.tags }.to raise_error(/tag listing failed with HTTP 404/)
  end

  it 'never leaves the origin for a pagination link or a location', :aggregate_failures do
    server.manifests['1.0.0'] = '{}'
    server.link = '<http://localhost:1/next>; rel="next"'
    expect { registry.tags }.to raise_error(/another origin/)
    secure = described_class.new(origin: 'https://registry.example', repository: 'a')
    ['http://registry.example:443/x', 'https://registry.example:444/x', 'https://user:pw@registry.example/x'].each do |location|
      expect { secure.send(:same_origin, location) }.to raise_error(/another origin/), location
    end
  end

  it 'sends the password to a token realm on another origin, and only the token to the registry', :aggregate_failures do
    realm = FakeRegistryServer.new
    server.realm = "#{realm.origin}/token"
    server.token = realm.token
    registry.tags
    expect(realm.requests.map { |request| request.headers['authorization'] }).to eq([basic])
    expect(server.requests.map { |request| request.headers['authorization'] }).to eq([nil, 'Bearer registry-token'])
    realm.close
  end

  it 'uses no proxy and never retries' do
    connections = []
    allow(Net::HTTP).to receive(:new).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap { |http| connections << [arguments.last, http] }
    end
    registry.tags
    expect(connections.map { |proxy, http| [proxy, http.max_retries] }.uniq).to eq([[nil, 0]])
  end

  it 'refuses another digest than the one it sent' do
    server.wrong_digest = true
    expect { publish }.to raise_error(/stored sha256:\h+ as sha256:0+/)
  end

  it 'refuses responses it cannot trust', :aggregate_failures do
    expect { registry.send(:listed, Struct.new(:body).new('{"tags":1}')) }.to raise_error(/tag list is invalid/)
    expect { registry.send(:listed, Struct.new(:body).new('[]')) }.to raise_error(/tag list is invalid/)
    expect { registry.send(:authorize, 'Digest realm="x"') }.to raise_error(/neither Bearer nor Basic/)
    expect { registry.send(:parsed_token, '{}') }.to raise_error(/holds no token/)
    expect { registry.send(:realm, { 'realm' => 'http://[' }) }.to raise_error(/realm is invalid/)
    expect { registry.send(:same_origin, 'http://[') }.to raise_error(/invalid location/)
  end

  it 'keeps a token response out of errors', :aggregate_failures do
    server.token_body = 'leaked-token'
    expect { registry.tags }.to raise_error do |error|
      expect(error.full_message).not_to include('leaked-token')
    end
  end

  it 'keeps URLs out of network errors', :aggregate_failures do
    closed = described_class.new(origin: 'http://127.0.0.1:1', repository: 'acme/widget', credentials: credentials)
    expect { closed.tags }.to raise_error(RubyGemRelease::ContainerTarget::Error, described_class::FAILED) { |error| expect(error.cause).to be_nil }
  end

  it 'allows plain HTTP only on loopback', :aggregate_failures do
    expect { described_class.new(origin: 'http://ghcr.io', repository: 'a') }.to raise_error(ArgumentError, /HTTPS/)
    expect(registry.inspect).not_to include('secret')
    expect("#{credentials} #{credentials.inspect}").not_to include('secret')
  end

  it 'refuses a token realm without HTTPS for an HTTPS registry' do
    secure = described_class.new(origin: 'https://registry.example', repository: 'a')
    expect { secure.send(:realm, { 'realm' => server.origin }) }.to raise_error(/realm is not HTTPS/)
  end
end
