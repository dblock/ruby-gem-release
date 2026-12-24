# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/container_publisher'
require 'ruby-gem-release/workflow/semantic_ruby_gem'
require 'ruby-gem-release/release'
require_relative '../fixtures/fake_registry_server'
require_relative '../fixtures/image_archive'
require 'stringio'
require 'tmpdir'

RSpec.describe RubyGemRelease::ContainerPublisher do
  let(:servers) { [FakeRegistryServer.new, FakeRegistryServer.new] }
  let(:release) { RubyGemRelease::Release.new(version: '1.0.0', gemspec_version: '1.0.0', date: Date.new(2026, 1, 1)) }
  let(:containers) do
    servers.each_with_index.map do |server, index|
      auth = { auth: :variables, username_variable: 'GITHUB_ACTOR', token_variable: 'GH_TOKEN' }
      container = RubyGemRelease::ContainerTarget.new(registry: "registry#{index}.example", repository: 'acme/widget', images: ['*-amd64.tar'], **auth)
      container.define_singleton_method(:origin) { server.origin }
      container
    end
  end
  let(:directory) { Dir.mktmpdir }
  let(:image) { File.join(directory, 'widget-amd64.tar').tap { |path| File.binwrite(path, ImageArchive.docker('amd64', 'layer')) } }

  def provider
    RubyGemRelease::ExecutionProvider.new(environment: { 'GITHUB_ACTOR' => 'octocat', 'GH_TOKEN' => 'secret' })
  end

  after do
    servers.each(&:close)
    FileUtils.remove_entry(directory)
  end

  def publish(files = [image], output = StringIO.new)
    described_class.new(containers).publish!(release, files, provider: provider, output: output)
    output.string
  end

  it 'completes the other registries when one fails, names the failed one, and finishes it on a rerun', :aggregate_failures do
    servers.first.fail_tags = true
    expect { publish }.to raise_error(RubyGemRelease::ContainerTarget::Error,
                                      %r{\AContainer publication failed for 1 of 2 registries\. Read each registry before retrying\. registry0\.example/acme/widget: })
    expect(servers.last.manifests.keys).to include('1.0.0', 'latest')

    servers.first.fail_tags = false
    servers.last.requests.clear
    publish
    expect(servers.first.manifests.keys).to include('1.0.0', 'latest')
    expect(servers.last.writes.map(&:path)).not_to include(a_string_including('/blobs/'))
  end

  it 'fails when no retained asset matches' do
    expect { publish([]) }.to raise_error(/No retained release asset is a container image for registry0/)
  end

  it 'reads only the images for a suffixed version', :aggregate_failures do
    suffixed = release.with_version('1.1.0.rc1')
    described_class.new(containers).check!(suffixed, [image], provider: provider)
    output = StringIO.new
    described_class.new(containers).publish!(suffixed, [image], provider: provider, output: output)
    expect(servers.flat_map(&:requests)).to be_empty
    expect(output.string).to include('takes no image tags')
    expect { described_class.new(containers).check!(suffixed, [__FILE__], provider: provider) }.to raise_error(/No retained release asset/)
  end

  it 'computes the digest each repository will hold without connecting, and none for a suffixed version', :aggregate_failures do
    publisher = described_class.new(containers)
    digests = publisher.digests(release, [image])
    expect(publisher.digests(release.with_version('1.1.0.rc1'), [image])).to eq({})
    expect(servers.flat_map(&:requests)).to be_empty
    publish
    expect(digests.keys).to eq(%w[registry0.example/acme/widget registry1.example/acme/widget])
    expect(digests.values).to eq(servers.map { |server| Digest::SHA256.hexdigest(server.manifests.fetch('1.0.0')) })
    expect { publisher.digests(release, []) }.to raise_error(/Container digest failed for 2 of 2 registries.*No retained release asset/)
  end

  it 'reports logins and published versions before the images are built', :aggregate_failures do
    publish
    servers.last.manifests.clear
    expect(described_class.new(containers).preflight('1.0.0', provider: provider))
      .to eq(['Read registry0.example/acme/widget, which already holds 1.0.0. Publication keeps it only for the same images.', 'Read registry1.example/acme/widget.'])
    expect(described_class.new(containers).preflight('1.0.0.rc1', provider: provider)).to eq(['Skipped container registries: 1.0.0.rc1 takes no image tags.'])
  end

  it 'reads credentials from the named variables or the GitHub environment', :aggregate_failures do
    auth = { auth: :variables, username_variable: 'USER_NAME', token_variable: 'PASSWORD' }
    container = RubyGemRelease::ContainerTarget.new(registry: 'registry.example', repository: 'a', images: ['x'], **auth)
    expect { container.connect(provider) }.to raise_error('Set the USER_NAME environment variable to publish to registry.example/a.')
    default = RubyGemRelease::ContainerTarget.new(registry: 'ghcr.io', repository: 'a', images: ['x'])
    expect { default.connect(RubyGemRelease::ExecutionProvider.new(environment: {})) }.to raise_error(/Set the GITHUB_TOKEN/)
    expect(default.connect(RubyGemRelease::ExecutionProvider.new(environment: { 'GITHUB_TOKEN' => 't', 'GITHUB_ACTOR' => 'a' }))).to be_a(RubyGemRelease::ContainerTarget::Registry)
  end

  it 'keeps the GitHub token on ghcr.io', :aggregate_failures do
    settings = { repository: 'a', images: ['x'] }
    allow(Net::HTTP).to receive(:new).and_call_original
    ['registry.example', 'ghrc.io', 'ghcr.io.example.com', 'sub.ghcr.io', 'ghcr.io:443', 'containers.github.com'].each do |registry|
      message = "Container auth :github_token is only for ghcr.io. Set auth: :variables, username_variable:, and token_variable: for #{registry}."
      [{}, { auth: :github_token }].each do |auth|
        expect { RubyGemRelease::ContainerTarget.new(registry: registry, **settings, **auth) }.to raise_error(ArgumentError, message)
      end
      variables = { auth: :variables, username_variable: 'USER_NAME', token_variable: 'PASSWORD' }
      expect(RubyGemRelease::ContainerTarget.new(registry: registry, **settings, **variables)).to have_attributes(variables)
    end
    expect(RubyGemRelease::ContainerTarget.new(registry: 'GHCR.io', **settings).auth).to eq(:github_token)
    expect(Net::HTTP).not_to have_received(:new)
  end

  it 'refuses invalid settings', :aggregate_failures do
    valid = { registry: 'ghcr.io', repository: 'acme/widget', images: ['*.tar'] }
    { registry: ['https://ghcr.io', 'a@ghcr.io', 'ghcr.io/x', ''], repository: ['', 'Acme/widget', 'a//b', 'a/../b', 'a/'], images: [[], [''], '*.tar'],
      auth: [:token, true, { username_variable: 'A', token_variable: 'B' }] }.each do |key, values|
      values.each do |value|
        expect { RubyGemRelease::ContainerTarget.new(**valid, key => value) }.to raise_error(ArgumentError, /\.\z/), "#{key}: #{value.inspect}"
      end
    end
    [{ username_variable: 'A' }, { token_variable: 'B' }, { username_variable: 'A', token_variable: 'B' }].each do |names|
      expect { RubyGemRelease::ContainerTarget.new(**valid, **names) }.to raise_error(ArgumentError, 'Container username_variable: and token_variable: need auth: :variables.')
    end
    [{}, { username_variable: 'A' }, { token_variable: 'B' }, { username_variable: 'A', token_variable: 'B C' }, { username_variable: 1, token_variable: 'B' }].each do |names|
      expect { RubyGemRelease::ContainerTarget.new(**valid, auth: :variables, **names) }
        .to raise_error(ArgumentError, 'Container auth :variables needs username_variable: and token_variable: that name environment variables.')
    end
    one = RubyGemRelease::ContainerTarget.new(**valid)
    two = RubyGemRelease::ContainerTarget.new(**valid, registry: 'GHCR.io')
    expect { described_class.new([one, two]) }.to raise_error(ArgumentError, 'containers lists ghcr.io/acme/widget twice.')
    expect { described_class.new([]) }.to raise_error(ArgumentError, /nonempty/)
  end

  it 'is accepted by the semantic workflow' do
    assets = RubyGemRelease::Assets.new(files: ['*'], package_command: ['true'], artifact_check_command: ['true'])
    workflow = RubyGemRelease::Workflow::SemanticRubyGem.new(version: RubyGemRelease::Version::RubyConstant.new(path: 'x.rb', constant: 'VERSION'),
                                                             assets: assets, containers: containers)
    expect(workflow.containers).to be_a(described_class)
  end

  it 'requires hosting and assets in a workflow', :aggregate_failures do
    options = { version: RubyGemRelease::Version::RubyConstant.new(path: 'x.rb', constant: 'VERSION'), changelog: nil, containers: containers }
    assets = RubyGemRelease::Assets.new(files: ['*'], package_command: ['true'], artifact_check_command: ['true'])
    expect { RubyGemRelease::Workflow::RubyGem.new(**options) }.to raise_error(ArgumentError, 'containers require host: and assets:.')
    expect { RubyGemRelease::Workflow::RubyGem.new(**options, assets: assets, host: nil) }.to raise_error(ArgumentError, /host: and assets:/)
    expect(RubyGemRelease::Workflow::RubyGem.new(**options, assets: assets).containers).to be_a(described_class)
  end
end
