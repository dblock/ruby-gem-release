# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'
require_relative '../../fixtures/fake_registry_server'

RSpec.describe 'Container publication integration' do
  include RubyGemRelease::RSpec

  let(:server) { FakeRegistryServer.new }
  let(:package) do
    +<<~RUBY
      require_relative 'image_archive'
      Dir.mkdir('dist') unless Dir.exist?('dist')
      %w[amd64 arm64].each { |architecture| File.binwrite("dist/example-\#{architecture}.tar", ImageArchive.docker(architecture, 'shared', architecture)) }
    RUBY
  end

  after { server.close }

  def write_project(project)
    project.environment.update('CONSUMER_REGISTRY' => server.origin, 'GITHUB_ACTOR' => 'octocat', 'GH_TOKEN' => 'fixture-token')
    project.write('Rakefile', File.read('spec/fixtures/containers_consumer.rb'))
    project.write('.gitignore', "/dist/\n")
    project.write('lib/example/version.rb', "module Example\n  VERSION = '0.2.0'\nend\n")
    project.write('example.gemspec', "require_relative 'lib/example/version'\nGem::Specification.new do |spec|\n  spec.name = 'example'\n  " \
                                     "spec.version = Example::VERSION\n  spec.authors = ['Fixture']\n  spec.summary = 'Container fixture'\n  " \
                                     "spec.files = ['lib/example/version.rb']\nend\n")
    project.write('tasks/image_archive.rb', File.read('spec/fixtures/image_archive.rb'))
    project.write('tasks/package.rb', package)
    project.commit!('Initial release')
  end

  def remote_tags(project)
    project.git('--git-dir', project.remote, 'tag')
  end

  def hosted(project)
    File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'hosting', '0.2.0.gem')
  end

  def preserve(project)
    project.environment['INPUT_VERSION'] = ''
    %w[release:workflow:capture release:prepare release:validate release:workflow:resolve release:workflow:preserve].each { |name| project.run_task(name) }
  end

  it 'pushes one index of both platforms after the hosted release, and writes nothing on a retry', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      preserve(project)
      expect(server.writes).to be_empty
      expect(project.run_task('release:publish')).to include('ghcr.io/acme/widget holds 0.2.0, 0.2, latest.')
      index = JSON.parse(server.manifests.fetch('latest'))
      expect(index['manifests'].map { |entry| entry.dig('platform', 'architecture') }).to eq(%w[amd64 arm64])
      expect(server.blobs.size).to eq(5)
      expect(File).to exist(hosted(project))

      server.requests.clear
      project.run_task('release:publish')
      expect(server.writes).to be_empty
    end
  end

  it 'stops before the release tag, the gem, and the hosted release when the version tag holds another image', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      server.manifests['0.2.0'] = '{}'
      expect { preserve(project) }.to raise_error(/never replaced/)
      expect(project.git('tag')).to eq('')
      expect(remote_tags(project)).to eq('')
      expect(File).not_to exist(hosted(project))
      expect(server.writes).to be_empty
    end
  end

  def subjects(project)
    File.readlines(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'release-attestation-subjects.txt'), chomp: true).to_h { |line| line.split('  ').reverse }
  end

  it 'attests each image by the digest that the registry then holds, before anything is published', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment['INPUT_ATTESTATIONS'] = 'build-provenance'
      preserve(project)
      server.requests.clear
      expect(project.run_task('release:workflow:attestation_subjects')).to include('ghcr.io/acme/widget sha256:')
      expect(server.requests).to be_empty
      expect(subjects(project).keys).to eq(%w[example-0.2.0.gem example-amd64.tar example-arm64.tar example-0.2.0.assets.json ghcr.io/acme/widget])

      expect { project.run_task('release:publish') }.to raise_error(/attestations asks for build-provenance, but the attestation step produced no such attestation/)
      expect([server.writes, remote_tags(project), File.exist?(hosted(project))]).to eq([[], '', false])

      project.environment['RELEASE_ATTESTATIONS'] = 'build-provenance'
      expect(project.run_task('release:publish')).to include('Publishing 4 files and 1 image with build provenance attestation.')
      expect(Digest::SHA256.hexdigest(server.manifests.fetch('0.2.0'))).to eq(subjects(project).fetch('ghcr.io/acme/widget'))
    end
  end

  it 'never takes the SBOM for an image, and attests both', :aggregate_failures do
    package.concat(%(File.write('dist/example.cdx.json', '{"bomFormat":"CycloneDX","serialNumber":"urn:uuid:1","specVersion":"1.6"}')\n))
    with_release_project do |project|
      write_project(project)
      project.environment.update('CONSUMER_IMAGES' => 'example*', 'CONSUMER_SBOM' => 'dist/example.cdx.json', 'INPUT_ATTESTATIONS' => 'sbom', 'RELEASE_ATTESTATIONS' => ' sbom')
      preserve(project)
      project.run_task('release:workflow:attestation_subjects')
      expect(subjects(project).keys).to include('example.cdx.json', 'ghcr.io/acme/widget')
      expect(project.run_task('release:publish')).to include('Publishing 5 files and 1 image with SBOM attestation.')
      expect(JSON.parse(server.manifests.fetch('0.2.0'))['manifests'].size).to eq(2)
    end
  end

  it 'publishes nothing when an image differs from the attested one', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      preserve(project)
      project.run_task('release:workflow:attestation_subjects')
      list = File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'release-attestation-subjects.txt')
      File.write(list, File.read(list).sub(%r{^\h{64}(?=  ghcr.io/)}, 'a' * 64))
      project.environment['RELEASE_ATTESTATIONS'] = 'build-provenance'
      expect { project.run_task('release:publish') }.to raise_error(%r{differs from the attested subjects: ghcr.io/acme/widget\. Nothing was published\.})
      expect([server.writes, remote_tags(project), File.exist?(hosted(project))]).to eq([[], '', false])
    end
  end

  it 'reads the registry in the preflight task' do
    with_release_project do |project|
      write_project(project)
      project.environment['INPUT_VERSION'] = ''
      project.run_task('release:workflow:capture')
      expect(project.run_task('release:workflow:preflight')).to include('Read ghcr.io/acme/widget.')
    end
  end

  it 'fails before the release tag when no retained asset is an image', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment['CONSUMER_IMAGES'] = '*.oci'
      expect { preserve(project) }.to raise_error(/No retained release asset is a container image/)
      expect(project.git('tag')).to eq('')
    end
  end

  it 'refuses containers without assets when the Rakefile loads' do
    with_release_project do |project|
      write_project(project)
      project.environment['CONSUMER_WITHOUT_ASSETS'] = 'true'
      expect { project.run_task('release:workflow:capture') }.to raise_error(/containers require host: and assets:\./)
    end
  end

  %w[github rubygems].each do |publish|
    it "checks the images of a channel build published to #{publish} without contacting the registry", :aggregate_failures do
      with_release_project do |project|
        write_project(project)
        project.environment['CONSUMER_PUBLISH'] = publish
        project.write('CHANGELOG.md', "# Changelog\n\n## [Unreleased]\n\n### Added\n\n- A feature.\n\n## [0.1.0] - 2026-01-01\n\n### Added\n\n- First release.\n")
        project.commit!('Add changelog')
        project.git('tag', 'v0.1.0')
        project.git('push', '--quiet', 'origin', 'v0.1.0')
        project.release!(version: 'next')
        project.run_task('release:workflow:attestation_subjects')
        expect(subjects(project).keys).to include('example-amd64.tar')
        expect(subjects(project).keys).not_to include('ghcr.io/acme/widget')
        expect(remote_tags(project)).to include('v0.2.0-next.1')
        expect(server.requests).to be_empty
      end
    end
  end
end
