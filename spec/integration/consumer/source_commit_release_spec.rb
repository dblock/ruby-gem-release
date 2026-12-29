# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'
require 'rubygems/package'
require_relative '../../fixtures/tag_only_project'

RSpec.describe 'Source commit release integration' do
  include RubyGemRelease::RSpec

  include_context 'with a tag-only project'

  let(:versioned_gemspec) { gemspec.sub('spec.version = Example::VERSION', "spec.version = ENV.fetch('RGR_RELEASE_VERSION', Example::VERSION)") }

  def write_source_project(project, specification: versioned_gemspec, **)
    project.environment['CONSUMER_TAG_UPDATES'] = 'none'
    write_project(project, **)
    project.write('README.md', "Use version 0.1.0.\n")
    project.write('example.gemspec', specification)
    project.commit!('Add the documentation')
    project.git('rev-parse', 'HEAD')
  end

  def published_version(project, name)
    Gem::Package.new(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'registry', name)).spec.version.to_s
  end

  it 'tags the source commit while the version file keeps a placeholder', :aggregate_failures do
    with_release_project do |project|
      source = write_source_project(project)
      release(project, version: '0.2.0')

      expect(remote(project, 'rev-parse', 'v0.2.0', 'master')).to eq("#{source}\n#{source}")
      expect(project.remote_file('v0.2.0', 'lib/example/version.rb')).to include("VERSION = '0.0.0'")
      expect(published(project)).to eq(%w[0.2.0.gem])
      expect(published_version(project, '0.2.0.gem')).to eq('0.2.0')
      expect(project.git('status', '--porcelain')).to eq('')
    end
  end

  it 'stops before it tags or publishes when the gem has the version of the file', :aggregate_failures do
    with_release_project do |project|
      write_source_project(project, specification: gemspec)
      message = /Built version 0\.0\.0\S* does not match \S+\. The gemspec gets the released version as RGR_RELEASE_VERSION\./
      expect { release(project, version: '0.2.0') }.to raise_error(message)
      expect { release(project, version: 'next') }.to raise_error(message)
      expect(remote(project, 'tag')).to eq('')
    end
  end

  { 'a reference' => ['CONSUMER_REFERENCES', 'README.md', ''], 'a hook' => ['CONSUMER_HOOK', 'generated.txt', '?? generated.txt'] }.each do |cause, (variable, file, left)|
    it "stops before it builds when #{cause} changes a file", :aggregate_failures do
      with_release_project do |project|
        write_source_project(project)
        project.environment[variable] = 'yes'
        expect { release(project, version: '0.2.0') }.to raise_error(/but these files changed:.*\n  .. "#{Regexp.escape(file)}"\nCommit the changes/)
        expect(project.git('status', '--porcelain')).to eq(left)
        expect(remote(project, 'tag')).to eq('')
        expect(Dir.exist?(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'registry'))).to be(false)
      end
    end
  end

  %w[build publish push host].each do |stage|
    it "finishes a release that failed before #{stage}, after the branch moved", :aggregate_failures do
      with_release_project do |project|
        source = write_source_project(project)
        fail_at(project, stage) { expect { release(project, version: '0.2.0') }.to raise_error(/The service is unavailable/) }
        moved = commit(project, 'A later change')
        release(project, version: '0.2.0', from: source)

        expect(remote(project, 'rev-parse', 'v0.2.0', 'master')).to eq("#{source}\n#{moved}")
        expect(published(project)).to eq(%w[0.2.0.gem])
      end
    end
  end

  it 'never takes the tag of another commit, or a lower version', :aggregate_failures do
    with_release_project do |project|
      source = write_source_project(project)
      commit(project, 'A later change')
      release(project, version: '0.2.0')
      expect { release(project, version: '0.2.0', from: source) }.to raise_error(/v0\.2\.0 is already released from another commit/)
      expect { release(project, version: '0.1.0') }.to raise_error(/version 0\.1\.0 is not higher than 0\.2\.0/)
    end
  end

  it 'tags the tested commit of a channel, and finds that build in another run', :aggregate_failures do
    with_release_project do |project|
      source = write_source_project(project)
      release(project, version: '0.1.0')
      tested = commit(project, 'A change')
      2.times { release(project, version: 'next') }
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.1-next.1")
      expect(remote(project, 'rev-parse', 'v0.1.0', 'v0.1.1-next.1^{commit}')).to eq("#{source}\n#{tested}")
    end
  end

  [nil, '0.5.0'].each do |version|
    it "refuses a new channel build of a commit without the highest stable release, with #{version || 'a placeholder'} in the version file", :aggregate_failures do
      with_release_project do |project|
        first = write_source_project(project, version: version || '0.0.0')
        released = commit(project, 'A change')
        release(project, version: 'next', from: first)
        built = remote(project, 'tag')
        release(project, version: '0.2.0', from: released)
        side = merge_side_branch(project, from: first)
        expect { release(project, version: 'next', from: side) }.to raise_error(/source commit #{side} does not include #{released}, which v0\.2\.0 was released from/)
        release(project, version: 'next', from: first)
        expect(remote(project, 'tag').split("\n")).to contain_exactly(built, 'v0.2.0')
        release(project, version: 'next', from: released)
        expect(remote(project, 'tag').split("\n").size).to eq(3)
      end
    end
  end

  it 'does not take a source commit with the title of a release commit for one', :aggregate_failures do
    with_release_project do |project|
      parent = write_source_project(project)
      source = commit(project, 'Prepare release 0.2.0')
      2.times { release(project, version: '0.2.0') }
      expect { release(project, version: 'next', from: parent) }.to raise_error(/source commit #{parent} does not include #{source}, which v0\.2\.0 was released from/)
      release(project, version: 'next')
      expect(remote(project, 'tag')).to eq("v0.2.0\nv0.2.1-next.1")
      expect(remote(project, 'rev-parse', 'v0.2.0', 'v0.2.1-next.1^{commit}')).to eq("#{source}\n#{source}")
    end
  end

  it 'finishes the lower of two versions of one source commit' do
    with_release_project do |project|
      source = write_source_project(project)
      release(project, version: '0.1.0')
      release(project, version: '0.2.0')
      release(project, version: '0.1.0')
      expect(remote(project, 'rev-parse', 'v0.1.0', 'v0.2.0')).to eq("#{source}\n#{source}")
    end
  end

  %w[push host].each do |stage|
    it "finishes a channel build that failed before #{stage}", :aggregate_failures do
      with_release_project do |project|
        source = write_source_project(project)
        fail_at(project, stage) { expect { release(project, version: 'next') }.to raise_error(/The service is unavailable/) }
        release(project, version: 'next', from: source)
        expect(remote(project, 'tag')).to eq('v0.0.0-next.1')
        expect(remote(project, 'rev-parse', 'v0.0.0-next.1^{commit}')).to eq(source)
      end
    end
  end

  it 'makes a new channel build after a change of the setting', :aggregate_failures do
    with_release_project do |project|
      source = write_source_project(project)
      project.environment['CONSUMER_TAG_UPDATES'] = 'commit'
      release(project, version: 'next')
      project.environment['CONSUMER_TAG_UPDATES'] = 'none'
      release(project, version: 'next')
      project.environment['CONSUMER_TAG_UPDATES'] = 'commit'
      release(project, version: 'next')
      expect(remote(project, 'tag')).to eq("v0.0.0-next.1\nv0.0.0-next.2")
      expect(remote(project, 'rev-parse', 'v0.0.0-next.1^', 'v0.0.0-next.2^{commit}')).to eq("#{source}\n#{source}")
    end
  end

  it 'takes the version of a semantic release from the commits', :aggregate_failures do
    with_release_project do |project|
      project.environment.update('CONSUMER_SEMANTIC' => 'yes', 'CONSUMER_CHANGELOG' => 'none')
      write_source_project(project, version: '0.0.0.dev')
      first = commit(project, 'feat: Add a feature')
      2.times { release(project) }
      second = commit(project, 'fix: Repair it')
      release(project)
      expect(remote(project, 'tag')).to eq("v1.0.0\nv1.0.1")
      expect(remote(project, 'rev-parse', 'v1.0.0', 'v1.0.1')).to eq("#{first}\n#{second}")
      expect(published(project)).to eq(%w[1.0.0.gem 1.0.1.gem])
    end
  end

  it 'releases to GitHub alone' do
    with_release_project do |project|
      source = write_source_project(project)
      project.environment['CONSUMER_GITHUB_ONLY'] = 'yes'
      release(project, version: '0.2.0')
      expect(remote(project, 'rev-parse', 'v0.2.0')).to eq(source)
    end
  end
end
