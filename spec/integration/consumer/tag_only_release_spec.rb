# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'
require 'rubygems/package'

RSpec.describe 'Tag-only release integration' do
  include RubyGemRelease::RSpec

  let(:gemspec) do
    <<~RUBY
      require_relative 'lib/example/version'
      Gem::Specification.new do |spec|
        spec.name = 'example'
        spec.version = Example::VERSION
        spec.authors = ['Fixture']
        spec.summary = 'Tag-only release fixture'
        spec.files = ['lib/example/version.rb']
      end
    RUBY
  end

  def section(version, note)
    "## [#{version}] - 2026-01-0#{version[2]}\n\n### Added\n\n- #{note}\n"
  end

  def write_project(project, version: '0.0.0', changelog: "# Changelog\n\n#{section('0.2.0', 'A feature.')}\n#{section('0.1.0', 'First release.')}")
    project.environment.update('RELEASE_TEST_LIB' => ENV.fetch('RELEASE_CONSUMER_LIB', File.expand_path('lib')))
    project.write('Rakefile', File.read('spec/fixtures/tag_only_consumer.rb'))
    project.write('CHANGELOG.md', changelog)
    project.write('lib/example/version.rb', "module Example\n  VERSION = '#{version}'\nend\n")
    project.write('example.gemspec', gemspec)
    project.commit!('Initial commit')
    project.git('rev-parse', 'HEAD')
  end

  # A new run starts from a commit of the branch, as on a new runner, with only the tags of the remote.
  def new_run(project, commit = 'origin/master')
    project.git('switch', '--quiet', 'master')
    project.git('reset', '--quiet', '--hard', commit)
    tags = project.git('tag').split("\n")
    project.git('tag', '--delete', *tags) unless tags.empty?
    project.git('fetch', '--quiet', '--tags', 'origin')
  end

  def release(project, version: '', from: 'origin/master')
    new_run(project, from)
    project.release!(version: version)
  end

  def remote(project, *arguments)
    project.git('--git-dir', project.remote, *arguments)
  end

  def commit(project, message, path = 'lib/example.rb')
    project.git('switch', '--quiet', 'master')
    project.git('reset', '--quiet', '--hard', 'origin/master')
    project.write(path, "# #{message}\n")
    project.commit!(message)
    project.git('rev-parse', 'HEAD')
  end

  def fail_at(project, stage)
    project.environment['CONSUMER_FAILURE'] = stage
    yield
  ensure
    project.environment.delete('CONSUMER_FAILURE')
  end

  def published(project)
    Dir.children(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'registry')).grep(/\.gem\z/).sort
  end

  it 'pushes only the tag, at a release commit that names the setting', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      release(project, version: '0.2.0')

      expect(remote(project, 'rev-parse', 'master')).to eq(source)
      expect(project.git('rev-parse', 'master')).to eq(source)
      expect(remote(project, 'rev-parse', 'v0.2.0^')).to eq(source)
      expect(remote(project, 'log', '-1', '--format=%B', 'v0.2.0')).to eq("Prepare release 0.2.0\n\nBranch-Updates: none")
      expect(project.remote_file('v0.2.0', 'lib/example/version.rb')).to include("VERSION = '0.2.0'")
      expect(published(project)).to eq(%w[0.2.0.gem])
    end
  end

  it 'tags the source commit when the release changes no file' do
    with_release_project do |project|
      write_project(project)
      source = commit(project, "Set the version\nmodule Example\n  VERSION = '0.2.0'\nend", 'lib/example/version.rb')
      release(project, version: '0.2.0')
      expect(remote(project, 'rev-parse', 'v0.2.0')).to eq(source)
    end
  end

  it 'stops before any edit without a version, or without a dated changelog section', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      expect { release(project) }.to raise_error(/a tag-only release needs an explicit version/)
      expect { release(project, version: '0.3.0') }.to raise_error(/the changelog has no dated section for 0\.3\.0.*date it in a pull request first/)
      expect(project.git('status', '--porcelain', '--', 'lib', 'CHANGELOG.md')).to eq('')
      expect(remote(project, 'tag')).to eq('')
    end
  end

  it 'releases several versions from one commit, and refuses a lower one', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project, changelog: "# Changelog\n\n#{%w[0.3.0 0.2.0 0.1.0].map { |version| section(version, 'A change.') }.join("\n")}")
      release(project, version: '0.1.0')
      release(project, version: '0.3.0')
      expect(remote(project, 'rev-parse', 'v0.1.0^', 'v0.3.0^')).to eq("#{source}\n#{source}")
      expect { release(project, version: '0.2.0') }.to raise_error(/version 0\.2\.0 is not higher than 0\.3\.0/)
    end
  end

  it 'compares with releases of the branch that later commits have, and never takes the tag of another commit', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      commit(project, 'A later change')
      release(project, version: '0.2.0')
      expect { release(project, version: '0.1.0', from: source) }.to raise_error(/version 0\.1\.0 is not higher than 0\.2\.0/)
      expect { release(project, version: '0.2.0', from: source) }.to raise_error(/v0\.2\.0 is already released from another commit; release a higher version/)
    end
  end

  %w[build publish push host].each do |stage|
    it "finishes a release that failed before #{stage}, after the branch moved", :aggregate_failures do
      with_release_project do |project|
        source = write_project(project)
        fail_at(project, stage) { expect { release(project, version: '0.2.0') }.to raise_error(/The service is unavailable/) }
        tagged = remote(project, 'tag').empty? ? nil : remote(project, 'rev-parse', 'v0.2.0')
        moved = commit(project, 'A later change')
        release(project, version: '0.2.0', from: source)

        expect(remote(project, 'rev-parse', 'master')).to eq(moved)
        expect(remote(project, 'rev-parse', 'v0.2.0^')).to eq(source)
        expect(remote(project, 'rev-parse', 'v0.2.0')).to eq(tagged) if tagged
        expect(published(project)).to eq(%w[0.2.0.gem])
      end
    end
  end

  it 'still knows its releases after the setting is push' do
    with_release_project do |project|
      write_project(project)
      release(project, version: '0.2.0')
      project.environment['CONSUMER_BRANCH_UPDATES'] = 'push'
      commit(project, 'A later change')
      expect { release(project, version: '0.1.0') }.to raise_error(/version 0\.1\.0 is not higher than 0\.2\.0/)
    end
  end

  context 'with semantic releases' do
    def write_semantic_project(project)
      project.environment['CONSUMER_SEMANTIC'] = 'yes'
      write_project(project, version: '0.0.0.dev')
      commit(project, 'feat: Add a feature')
    end

    it 'needs no version, starts the next release after the last one, and leaves the branch alone', :aggregate_failures do
      with_release_project do |project|
        write_semantic_project(project)
        release(project)
        tip = commit(project, 'fix: Repair it')
        release(project)

        expect(remote(project, 'tag')).to eq("v1.0.0\nv1.0.1")
        expect(remote(project, 'rev-parse', 'master')).to eq(tip)
        notes = project.remote_file('v1.0.1', 'CHANGELOG.md')
        expect(notes).to include('Repair it')
        expect(notes).not_to include('Add a feature')
      end
    end

    it 'finishes a release on a later day with the date of its release commit', :aggregate_failures do
      with_release_project do |project|
        write_semantic_project(project)
        project.environment.update('CONSUMER_NOW' => '1767225600', 'GIT_COMMITTER_DATE' => '1767225600 +0000')
        release(project)
        project.environment.update('CONSUMER_NOW' => '1767484800', 'GIT_COMMITTER_DATE' => '1767484800 +0000')
        release(project)
        release(project, version: '1.0.0')

        expect(remote(project, 'tag')).to eq('v1.0.0')
        expect(project.remote_file('v1.0.0', 'CHANGELOG.md')).to include('## 1.0.0 (2026/01/01)')
      end
    end

    it 'finishes the release of the commit without a version, and makes a higher one with it', :aggregate_failures do
      with_release_project do |project|
        source = write_semantic_project(project)
        release(project)
        tagged = remote(project, 'rev-parse', 'v1.0.0')
        commit(project, 'docs: Explain it')
        release(project, from: source)
        expect(remote(project, 'tag')).to eq('v1.0.0')

        release(project, version: '1.4.0', from: source)
        release(project, from: source)
        expect(remote(project, 'tag')).to eq("v1.0.0\nv1.4.0")
        expect(remote(project, 'rev-parse', 'v1.0.0', 'v1.4.0^')).to eq("#{tagged}\n#{source}")
      end
    end
  end

  it 'builds a channel on the next patch while the version file is a placeholder, and finishes an old build', :aggregate_failures do
    with_release_project do |project|
      first = write_project(project)
      release(project, version: 'next')
      release(project, version: '0.1.0')
      commit(project, 'A change')
      release(project, version: 'next')
      expect(remote(project, 'tag')).to eq("v0.0.0-next.1\nv0.1.0\nv0.1.1-next.1")
      expect(project.remote_file('v0.1.1-next.1', 'lib/example/version.rb')).to include("VERSION = '0.1.1.pre.next.1'")
      expect(remote(project, 'tag', '-l', '--format=%(contents)', 'v0.1.1-next.1')).to include('Changes since v0.1.0:', '- A change')

      release(project, version: 'next', from: first)
      expect(remote(project, 'tag')).to eq("v0.0.0-next.1\nv0.1.0\nv0.1.1-next.1")
      expect(project.remote_file('master', 'lib/example/version.rb')).to include("VERSION = '0.0.0'")
    end
  end

  it 'refuses a channel build of a commit that a later build or release already includes', :aggregate_failures do
    with_release_project do |project|
      first = write_project(project)
      second = commit(project, 'A change')
      commit(project, 'Another change')
      release(project, version: '0.1.0', from: second)
      expect { release(project, version: 'next', from: first) }.to raise_error(/source commit #{first} does not include #{second}, which v0\.1\.0 was released from/)
      release(project, version: 'next', from: second)
      release(project, version: 'next')
      release(project, version: '0.2.0', from: second)
      expect { release(project, version: 'next', from: first) }.to raise_error(/source commit #{first} does not include #{second}, which v0\.2\.0 was released from/)
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.1-next.1\nv0.1.1-next.2\nv0.2.0")
    end
  end

  # A change that a side branch started before a release, and that a merge brings to the branch after it.
  def merge_side_branch(project, from:, version: nil)
    project.git('switch', '--quiet', '--force-create', 'side', from)
    project.write('lib/side.rb', "# Side\n")
    project.write('lib/example/version.rb', "module Example\n  VERSION = '#{version}'\nend\n") if version
    project.commit!('Change it on the side')
    side = project.git('rev-parse', 'HEAD')
    project.git('switch', '--quiet', 'master')
    project.git('merge', '--quiet', '--no-ff', '--message', 'Merge the side branch', 'side')
    project.git('push', '--quiet', 'origin', 'master')
    side
  end

  { none: nil, 'none with a higher version file': '0.5.0', push: '0.5.0' }.each do |setting, version|
    it "refuses a new channel build of a commit without the highest stable release, with #{setting}", :aggregate_failures do
      with_release_project do |project|
        project.environment['CONSUMER_BRANCH_UPDATES'] = setting.to_s.split.first
        first = write_project(project, version: version || '0.0.0')
        released = commit(project, 'A change')
        fail_at(project, 'host') { expect { release(project, version: 'next', from: first) }.to raise_error(/The service is unavailable/) }
        built = remote(project, 'tag')
        release(project, version: '0.2.0', from: released)
        new_run(project)
        side = merge_side_branch(project, from: first, version: version)

        message = /source commit #{side} does not include #{released}, which v0\.2\.0 was released from; start a new run from a newer commit/
        expect { release(project, version: 'next', from: side) }.to raise_error(message)
        expect(remote(project, 'tag').split("\n")).to contain_exactly(built, 'v0.2.0')
        release(project, version: 'next', from: first)
        expect(remote(project, 'tag').split("\n")).to contain_exactly(built, 'v0.2.0')
      end
    end
  end

  it 'builds a channel from the source commit of the highest stable release', :aggregate_failures do
    with_release_project do |project|
      first = write_project(project)
      release(project, version: '0.1.0')
      merge_side_branch(project, from: first)
      release(project, version: 'next', from: first)
      release(project, version: 'next')
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.1-next.1\nv0.1.1-next.2")
    end
  end

  it 'makes the same channel build as any other setting, which never belongs to the branch', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      commit(project, "Set the version\nmodule Example\n  VERSION = '0.1.0'\nend", 'lib/example/version.rb')
      release(project, version: 'next')
      expect(remote(project, 'log', '-1', '--format=%B', 'v0.1.0-next.1')).to eq('Prepare release 0.1.0.pre.next.1')
      release(project, version: '0.1.0')
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.0-next.1")
    end
  end
end
