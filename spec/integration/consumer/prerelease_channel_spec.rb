# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'
require 'rubygems/package'

RSpec.describe 'Prerelease channel integration' do
  include RubyGemRelease::RSpec

  let(:changelog) { "# Changelog\n\n## [Unreleased]\n\n### Added\n\n- A feature.\n\n## [0.1.0] - 2026-01-01\n\n### Added\n\n- First release.\n" }

  def write_project(project)
    project.environment.update('RELEASE_TEST_LIB' => ENV.fetch('RELEASE_CONSUMER_LIB', File.expand_path('lib')))
    project.write('Rakefile', File.read('spec/fixtures/prerelease_channel_consumer.rb'))
    project.write('CHANGELOG.md', changelog)
    project.write('lib/example/version.rb', "module Example\n  VERSION = '0.2.0'\nend\n")
    project.write('example.gemspec', "require_relative 'lib/example/version'\nGem::Specification.new do |spec|\n  spec.name = 'example'\n  " \
                                     "spec.version = Example::VERSION\n  spec.authors = ['Fixture']\n  spec.summary = 'Prerelease channel fixture'\n  " \
                                     "spec.files = ['lib/example/version.rb']\nend\n")
    project.commit!('Initial release')
    project.git('tag', 'v0.1.0')
    project.git('push', '--quiet', 'origin', 'v0.1.0')
  end

  # A new run starts from the tip of the branch, as on a new runner.
  def build(project, message, version: 'next')
    project.git('switch', '--quiet', 'master')
    if message
      project.write('lib/example.rb', "# #{message}\n")
      project.commit!(message)
    end
    project.release!(version: version)
    project.git('rev-parse', 'origin/master')
  end

  def remote(project, *arguments)
    project.git('--git-dir', project.remote, *arguments)
  end

  it 'tags each build in SemVer form, hosts the RubyGems prerelease, and commits nothing back', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      artifacts = project.environment.fetch('RELEASE_DATA_DIR')
      source = build(project, 'Add a feature (#7)')

      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0-next.1")
      expect(remote(project, 'rev-parse', 'master')).to eq(source)
      expect(project.git('rev-parse', 'master')).to eq(source)
      expect(remote(project, 'rev-parse', 'v0.2.0-next.1^{commit}^')).to eq(source)
      expect(project.remote_file('v0.2.0-next.1', 'lib/example/version.rb')).to include("VERSION = '0.2.0.pre.next.1'")
      expect(project.remote_file('v0.2.0-next.1', 'CHANGELOG.md')).to eq(changelog.strip)
      expect(project.remote_file('master', 'lib/example/version.rb')).to include("VERSION = '0.2.0'")
      expect(remote(project, 'tag', '-l', '--format=%(contents)', 'v0.2.0-next.1'))
        .to eq("Release 0.2.0.pre.next.1.\n\nChanges since v0.1.0:\n\n- Add a feature (#7)")
      hosted = File.join(artifacts, 'hosting', '0.2.0.pre.next.1.gem')
      expect(Gem::Package.new(hosted).spec.version.to_s).to eq('0.2.0.pre.next.1')
      expect(Gem::Package.new(hosted).spec.version).to be_prerelease
      expect(File).not_to exist(File.join(artifacts, 'registry'))

      expect(build(project, 'Fix a bug (#8)')).not_to eq(source)
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0-next.1\nv0.2.0-next.2")
      expect(project.remote_file('v0.2.0-next.2', 'lib/example/version.rb')).to include("VERSION = '0.2.0.pre.next.2'")

      second = remote(project, 'rev-parse', 'v0.2.0-next.2^{commit}')
      build(project, nil)
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0-next.1\nv0.2.0-next.2")
      expect(remote(project, 'rev-parse', 'v0.2.0-next.2^{commit}')).to eq(second)
      expect(Dir.children(File.join(artifacts, 'hosting')).grep(/\.gem\z/).sort).to eq(%w[0.2.0.pre.next.1.gem 0.2.0.pre.next.2.gem])
    end
  end

  it 'makes the same build from its exact version, and a rerun finishes it', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      artifacts = project.environment.fetch('RELEASE_DATA_DIR')
      expect { build(project, 'Add a feature (#7)', version: '0.2.0.pre.next.2') }.to raise_error(/0\.2\.0\.pre\.next\.2 is not the next build of the next channel, 0\.2\.0\.pre\.next\.1/)
      source = project.git('rev-parse', 'origin/master')

      2.times do
        expect(build(project, nil, version: '0.2.0.pre.next.1')).to eq(source)
        expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0-next.1")
        expect(remote(project, 'rev-parse', 'v0.2.0-next.1^{commit}^')).to eq(source)
      end
      expect(project.remote_file('v0.2.0-next.1', 'CHANGELOG.md')).to eq(changelog.strip)
      expect(File).to exist(File.join(artifacts, 'hosting', '0.2.0.pre.next.1.gem'))
      expect(File).not_to exist(File.join(artifacts, 'registry'))
    end
  end

  it 'releases a prerelease of no declared channel to the branch and the registry', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      source = project.git('rev-parse', 'origin/master')
      build(project, nil, version: '0.2.0.pre.beta.1')
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0.pre.beta.1")
      expect(remote(project, 'rev-parse', 'master')).not_to eq(source)
      expect(File).to exist(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'registry', '0.2.0.pre.beta.1.gem'))
    end
  end

  it 'publishes the RubyGems prerelease to a channel that lists the destination, and still pushes no branch', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment['CONSUMER_PUBLISH'] = 'github rubygems'
      source = build(project, 'Add a feature (#7)')
      archive = File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'registry', '0.2.0.pre.next.1.gem')
      expect(Gem::Package.new(archive).spec.version.to_s).to eq('0.2.0.pre.next.1')
      expect(remote(project, 'rev-parse', 'master')).to eq(source)
    end
  end

  it 'pushes the tag before publishing the gem, and a rerun finishes that build', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment.update('CONSUMER_PUBLISH' => 'github rubygems', 'CONSUMER_REGISTRY_DOWN' => '1')
      artifacts = project.environment.fetch('RELEASE_DATA_DIR')

      expect { build(project, 'Add a feature (#7)') }.to raise_error(/The registry is unavailable/)
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0-next.1")
      expect(File).not_to exist(File.join(artifacts, 'registry'))
      tagged = remote(project, 'rev-parse', 'v0.2.0-next.1^{commit}')

      project.environment.delete('CONSUMER_REGISTRY_DOWN')
      build(project, nil)
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0-next.1")
      expect(remote(project, 'rev-parse', 'v0.2.0-next.1^{commit}')).to eq(tagged)
      expect(File).to exist(File.join(artifacts, 'registry', '0.2.0.pre.next.1.gem'))
      expect(File).to exist(File.join(artifacts, 'hosting', '0.2.0.pre.next.1.gem'))
    end
  end

  it 'finishes a build after its stable version was released', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment.update('CONSUMER_PUBLISH' => 'github rubygems', 'CONSUMER_REGISTRY_DOWN' => '1')
      expect { build(project, 'Add a feature (#7)') }.to raise_error(/The registry is unavailable/)
      source = project.git('rev-parse', 'origin/master')
      project.environment.delete('CONSUMER_REGISTRY_DOWN')
      project.git('switch', '--quiet', 'master')
      project.release!

      project.git('reset', '--quiet', '--hard', source)
      project.release!(version: 'next')
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0\nv0.2.0-next.1")
      expect(File).to exist(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'registry', '0.2.0.pre.next.1.gem'))
    end
  end
end
