# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/release'

RSpec.describe RubyGemRelease::Changelog::GitHubReleaseNotes do
  let(:notes) { "## What's Changed\n\n* Add a feature by @dev in https://github.com/owner/example/pull/7\n\n\n**Full Changelog**: https://github.com/owner/example/compare/v0.1.0...v0.2.0" }
  let(:release) { RubyGemRelease::Release.new(version: '0.2.0', gemspec_version: '0.2.0', date: Date.new(2026, 12, 17)) }
  let(:source) { 'b' * 40 }
  let(:api) do
    Class.new do
      attr_accessor :response
      attr_reader :requests

      def initialize(response)
        @response = response
        @requests = []
      end

      def post(path, parameters)
        @requests << [path, parameters]
        raise @response if @response.is_a?(Exception)

        @response
      end
    end.new('body' => notes)
  end

  def history(previous)
    Class.new do
      define_method(:tag) { |head:, below:| previous if head && below == '0.2.0' }
    end.new
  end

  def run_git(directory, *arguments)
    output, error, status = Open3.capture3('git', '-C', directory, *arguments)
    raise error unless status.success?

    output.strip
  end

  it 'rejects handwritten changelog options and invalid repositories', :aggregate_failures do
    expect { described_class.new(placeholder: '- Your contribution here.') }.to raise_error(ArgumentError, /do not accept placeholder/)
    expect { described_class.new(sections: ['Added']) }.to raise_error(ArgumentError, /do not accept sections/)
    expect { described_class.new(path: 'CHANGELOG.md') }.to raise_error(ArgumentError, /do not use a changelog file/)
    expect { described_class.new(repository: 'owner') }.to raise_error(ArgumentError, %r{OWNER/REPO})
    expect(described_class.new(repository: 'owner/example')).not_to respond_to(:pending?)
  end

  it 'bounds the request by the release tag, the source commit, and the last stable release tag', :aggregate_failures do
    expect(described_class.new(api: api, history: history('v0.1.0')).generate_notes(release, source_commit: source)).to eq(notes)
    expect(described_class.new(api: api, history: history(nil)).generate_notes(release, source_commit: source)).to eq(notes)
    expect(api.requests).to eq([
                                 ['releases/generate-notes', { 'tag_name' => 'v0.2.0', 'target_commitish' => source, 'previous_tag_name' => 'v0.1.0' }],
                                 ['releases/generate-notes', { 'tag_name' => 'v0.2.0', 'target_commitish' => source }]
                               ])
  end

  it 'selects the highest stable release tag reachable from the source commit and below the release version' do
    Dir.mktmpdir do |directory|
      run_git(directory, 'init', '--quiet', '-b', 'master')
      commit = lambda do |message|
        run_git(directory, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', 'commit', '--quiet', '--allow-empty', '-m', message)
        run_git(directory, 'rev-parse', 'HEAD')
      end
      commit.call('First')
      %w[v0.1.0 v0.9.0 v0.10.0-rc1 release-1.0.0].each { |tag| run_git(directory, 'tag', tag) }
      head = commit.call('Second')
      run_git(directory, 'tag', 'v0.10.0')
      run_git(directory, 'switch', '--quiet', '-c', 'other')
      commit.call('Unreachable')
      run_git(directory, 'tag', 'v1.0.0')
      run_git(directory, 'switch', '--quiet', 'master')
      lookup = described_class::PreviousRelease.new
      Dir.chdir(directory) do
        expect(lookup.tag(head: head, below: '0.10.0')).to eq('v0.9.0')
        expect(lookup.tag(head: head, below: '0.11.0')).to eq('v0.10.0')
        expect(lookup.tag(head: head, below: '0.1.0')).to be_nil
        expect { lookup.tag(head: 'missing', below: '0.10.0') }.to raise_error(RuntimeError, /GitHub release notes Git command failed/)
      end
    end
  end

  it 'starts after a release that pushed only its tag, but not after one that was made from the same commit', :aggregate_failures do
    Dir.mktmpdir do |directory|
      run_git(directory, 'init', '--quiet', '-b', 'master')
      commit = lambda do |message|
        run_git(directory, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', 'commit', '--quiet', '--allow-empty', '-m', message)
        run_git(directory, 'rev-parse', 'HEAD')
      end
      source = commit.call('First')
      run_git(directory, 'checkout', '--quiet', '--detach')
      commit.call("Prepare release 1.0.0\n\nBranch-Updates: none")
      run_git(directory, 'tag', 'v1.0.0')
      run_git(directory, 'checkout', '--quiet', 'master')
      head = commit.call('Second')
      Dir.chdir(directory) do
        previous = described_class::PreviousRelease.new
        expect(previous.tag(head: source, below: '1.1.0')).to be_nil
        expect(previous.tag(head: head, below: '1.1.0')).to eq('v1.0.0')
      end
    end
  end

  it 'rejects empty notes, including a body with only the Full Changelog link' do
    [
      '',
      " \n",
      '**Full Changelog**: https://github.com/owner/example/compare/v0.1.0...v0.2.0',
      "## What's Changed\n\n\n**Full Changelog**: https://github.com/owner/example/commits/v0.2.0",
      "<!-- Release notes generated using configuration in .github/release.yml at master -->\n\n\n" \
      '**Full Changelog**: https://github.com/owner/example/compare/v0.1.0...v0.2.0'
    ].each do |body|
      api.response = { 'body' => body }
      expect { described_class.new(api: api, history: history(nil)).generate_notes(release, source_commit: source) }
        .to raise_error(ArgumentError, /GitHub generated empty release notes for v0\.2\.0/)
    end
  end

  it 'rejects responses without a body and stops on API failures' do
    generator = described_class.new(api: api, history: history(nil))
    [{}, { 'body' => nil }, []].each do |response|
      api.response = response
      expect { generator.generate_notes(release, source_commit: source) }.to raise_error(ArgumentError, /has no body/)
    end
    api.response = RuntimeError.new('GitHub API request failed (HTTP 403): Forbidden')
    expect { generator.generate_notes(release, source_commit: source) }.to raise_error(RuntimeError, /HTTP 403/)
  end

  it 'never reads or writes a changelog file' do
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        generator = described_class.new(api: api, history: history(nil))
        generator.release!(release)
        generator.next!(release.with_next_version('0.2.1'))
        expect(Dir.children(directory)).to be_empty
      end
    end
  end
end
