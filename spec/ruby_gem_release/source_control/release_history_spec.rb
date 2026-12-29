# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/source_control/release_history'
require 'open3'
require 'tmpdir'

RSpec.describe RubyGemRelease::SourceControl::ReleaseHistory do
  let(:history) { described_class.new { |*arguments| git(*arguments) } }

  around do |example|
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        git('init', '--quiet', '-b', 'master')
        git('config', 'user.name', 'Fixture')
        git('config', 'user.email', 'fixture@example.com')
        example.run
      end
    end
  end

  def git(*arguments)
    output, error, status = Open3.capture3('git', *arguments)
    raise error unless status.success?

    output.strip
  end

  def commit(message)
    git('commit', '--quiet', '--allow-empty', '-m', message)
    git('rev-parse', 'HEAD')
  end

  # A release commit on top of the checked-out commit, which only its tag keeps.
  def release_off_branch(version, message = described_class.message("Prepare release #{version}", :none))
    git('checkout', '--quiet', '--detach')
    commit(message)
    git('tag', '-a', "v#{version}", '-m', 'Release')
    git('checkout', '--quiet', 'master')
  end

  def versions(commit)
    history.of(commit).map(&:version).sort
  end

  it 'names the setting in the release commit only when the branch does not get the commit' do
    expect(described_class.message('Prepare release 1.2.3', :none)).to eq("Prepare release 1.2.3\n\nBranch-Updates: none")
    expect(described_class.message('Prepare release 1.2.3', :pull_request)).to eq("Prepare release 1.2.3\n\nBranch-Updates: pull-request")
    expect(described_class.message('Prepare release 1.2.3', :push)).to eq('Prepare release 1.2.3')
  end

  it 'has the releases in the history, and those made from a commit of the history', :aggregate_failures do
    first = commit('First')
    source = commit('Second')
    release_off_branch('1.0.0')
    release_off_branch('1.0.1.rc1')
    git('tag', 'v0.9.0', first)
    commit('Third')

    expect(versions('master')).to eq(%w[0.9.0 1.0.0 1.0.1.rc1])
    expect(versions(first)).to eq(%w[0.9.0])
    expect(history.of('master').find { |release| release.version == '1.0.0' }).to have_attributes(tag: 'v1.0.0', source: source, placed: source, off_branch?: true, stable?: true)
    expect(history.from(source).map(&:version).sort).to eq(%w[1.0.0 1.0.1.rc1])
    expect(history.from(first).map(&:version)).to eq(%w[0.9.0])
  end

  it 'leaves out release commits that do not name the setting, builds of a channel, and tags that are no commit', :aggregate_failures do
    source = commit('First')
    release_off_branch('1.0.0', 'Prepare release 1.0.0')
    release_off_branch('1.1.0-next.1', 'Prepare release 1.1.0.pre.next.1')
    release_off_branch('1.2.0', "Prepare release 1.2.0\n\nBranch-Updates: push")
    git('tag', 'v1.3.0', git('rev-parse', 'HEAD^{tree}'))

    expect(versions('master')).to eq([])
    expect(history.from(source).map(&:version).sort).to eq(%w[1.0.0 1.2.0])
  end

  it 'has no release in a repository without tags' do
    commit('First')
    expect(versions('master')).to eq([])
  end

  it 'reads tagged commits whose subjects are not valid text in the locale' do
    git('commit', '--quiet', '--allow-empty', '-m', "Merge caf\u00e9")
    git('tag', 'v1.0.0')
    ascii = described_class.new { |*arguments| git(*arguments).force_encoding(Encoding::US_ASCII) }
    expect(ascii.of('HEAD').map(&:version)).to eq(['1.0.0'])
  end

  it 'keeps the setting of a release whose pull request brings its commit to the branch' do
    source = commit('First')
    release_off_branch('1.0.0', described_class.message('Prepare release 1.0.0', :pull_request))
    expect(history.of('master')).to contain_exactly(have_attributes(version: '1.0.0', source: source, placed: source, updates: 'pull-request'))
  end
end
