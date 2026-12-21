# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'
require_relative '../../fixtures/fake_registry_server'

RSpec.describe 'Container publication integration' do
  include RubyGemRelease::RSpec

  let(:server) { FakeRegistryServer.new }
  let(:package) do
    <<~RUBY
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

  def checkpoint(project)
    project.environment['INPUT_VERSION'] = ''
    %w[release:workflow:capture release:validate release:prepare release:workflow:resolve release:workflow:checkpoint].each { |name| project.run_task(name) }
  end

  it 'pushes one index of both platforms after the hosted release, and writes nothing on a retry', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      checkpoint(project)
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
      expect { checkpoint(project) }.to raise_error(/never replaced/)
      expect(project.git('tag')).to eq('')
      expect(remote_tags(project)).to eq('')
      expect(File).not_to exist(hosted(project))
      expect(server.writes).to be_empty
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
      expect { checkpoint(project) }.to raise_error(/No retained release asset is a container image/)
      expect(project.git('tag')).to eq('')
    end
  end

  it 'refuses containers without assets when the Rakefile loads' do
    with_release_project do |project|
      write_project(project)
      project.environment['CONSUMER_WITHOUT_ASSETS'] = 'true'
      expect { project.run_task('release:workflow:capture') }.to raise_error(/containers require hosting and assets\./)
    end
  end

  %w[hosting destination].each do |publish|
    it "checks the images of a channel build published to #{publish} without contacting the registry", :aggregate_failures do
      with_release_project do |project|
        write_project(project)
        project.environment['CONSUMER_PUBLISH'] = publish
        project.write('CHANGELOG.md', "# Changelog\n\n## [Unreleased]\n\n### Added\n\n- A feature.\n\n## [0.1.0] - 2026-01-01\n\n### Added\n\n- First release.\n")
        project.commit!('Add changelog')
        project.git('tag', 'v0.1.0')
        project.git('push', '--quiet', 'origin', 'v0.1.0')
        project.release!(version: 'next')
        expect(remote_tags(project)).to include('v0.2.0-next.1')
        expect(server.requests).to be_empty
      end
    end
  end
end
