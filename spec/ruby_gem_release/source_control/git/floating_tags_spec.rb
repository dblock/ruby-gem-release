# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/source_control/git'
require 'tmpdir'

RSpec.describe RubyGemRelease::SourceControl::Git::FloatingTags do
  let(:directory) { Dir.mktmpdir }
  let(:remote) { File.join(directory, 'remote.git') }
  let(:git) { RubyGemRelease::SourceControl::Git.new(branch: 'master', directory: directory) }
  let(:kinds) { %i[major minor] }

  around do |example|
    original = ENV.to_h
    ENV.delete('SOURCE_COMMIT')
    ENV.delete('INPUT_VERSION')
    ENV.update('GIT_CONFIG_COUNT' => '2', 'GIT_CONFIG_KEY_0' => 'maintenance.auto', 'GIT_CONFIG_VALUE_0' => 'false', 'GIT_CONFIG_KEY_1' => 'gc.auto', 'GIT_CONFIG_VALUE_1' => '0')
    command('init', '--bare', '--quiet', '-b', 'master', remote)
    command('init', '--quiet', '-b', 'master', File.join(directory, 'checkout'))
    Dir.chdir(File.join(directory, 'checkout')) { example.run }
  ensure
    ENV.replace(original)
    FileUtils.remove_entry(directory)
  end

  before do
    git.configure!(name: 'Fixture', email: 'fixture@example.com')
    command('config', 'tag.gpgsign', 'false')
    command('config', 'commit.gpgsign', 'false')
    command('remote', 'add', 'origin', remote)
  end

  def command(*arguments)
    output, error, status = Open3.capture3('git', *arguments)
    raise error unless status.success?

    output.strip
  end

  # Commits and pushes a release of a version, and returns its commit.
  def release(version, message: version)
    command('commit', '--quiet', '--allow-empty', '-m', message)
    command('tag', "v#{version}")
    command('push', '--quiet', 'origin', 'master', "refs/tags/v#{version}")
    git.head
  end

  def remote_commit(name)
    command('--git-dir', remote, 'rev-parse', "refs/tags/#{name}^{commit}")
  end

  it 'creates the floating tags and moves them forward', :aggregate_failures do
    first = release('1.0.0')
    expect(git.move_floating_tags!('1.0.0', kinds)).to eq(%w[v1 v1.0])
    expect(remote_commit('v1')).to eq(first)

    second = release('1.1.0')
    expect(git.move_floating_tags!('1.1.0', kinds)).to eq(%w[v1 v1.1])
    expect([remote_commit('v1'), remote_commit('v1.0'), remote_commit('v1.1')]).to eq([second, first, second])
    expect(command('rev-parse', 'v1')).to eq(second)
  end

  it 'moves only the selected kinds' do
    release('1.0.0')
    expect(git.move_floating_tags!('1.0.0', %i[major])).to eq(%w[v1])
  end

  it 'does not push tags that are already at the release commit', :aggregate_failures do
    release('1.0.0')
    git.move_floating_tags!('1.0.0', kinds)
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_call_original
    expect(git.move_floating_tags!('1.0.0', kinds)).to eq(%w[v1 v1.0])
    expect(RubyGemRelease::SourceControl::Git).not_to have_received(:command).with('push', any_args)
  end

  it 'never moves a tag back to an older release', :aggregate_failures do
    old = release('1.0.0')
    newer = release('1.1.0')
    git.move_floating_tags!('1.1.0', kinds)
    command('checkout', '--quiet', '--detach', old)
    command('commit', '--quiet', '--allow-empty', '-m', 'Patch')
    command('tag', 'v1.0.1')
    command('push', '--quiet', 'origin', 'refs/tags/v1.0.1')

    expect(git.move_floating_tags!('1.0.1', kinds)).to eq(%w[v1.0])
    expect(remote_commit('v1')).to eq(newer)
  end

  it 'does not create a tag behind the highest release of its line', :aggregate_failures do
    old = release('1.0.0')
    release('1.1.0')
    command('checkout', '--quiet', '--detach', old)
    command('commit', '--quiet', '--allow-empty', '-m', 'Patch')
    command('tag', 'v1.0.1')
    command('push', '--quiet', 'origin', 'refs/tags/v1.0.1')

    expect(git.move_floating_tags!('1.0.1', kinds)).to eq(%w[v1.0])
    expect { remote_commit('v1') }.to raise_error(RuntimeError)
  end

  it 'finishes on a rerun after a push whose response was lost', :aggregate_failures do
    second = release('1.0.0')
    lost = false
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_wrap_original do |original, *arguments|
      output = original.call(*arguments)
      next output if lost || arguments.first != 'push'

      lost = true
      raise 'Git command failed: connection reset'
    end

    expect { git.move_floating_tags!('1.0.0', kinds) }.to raise_error(/connection reset/)
    expect(git.move_floating_tags!('1.0.0', kinds)).to eq(%w[v1 v1.0])
    expect(remote_commit('v1')).to eq(second)
  end

  it 'moves nothing when a tag changes after it was read', :aggregate_failures do
    first = release('1.0.0')
    git.move_floating_tags!('1.0.0', kinds)
    release('1.0.1')
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_wrap_original do |original, *arguments|
      original.call('push', '--quiet', 'origin', ':refs/tags/v1') if arguments.first == 'push' && arguments.include?('--atomic')
      original.call(*arguments)
    end

    expect { git.move_floating_tags!('1.0.1', kinds) }.to raise_error(/Git command failed/)
    expect(remote_commit('v1.0')).to eq(first)
  end

  it 'moves an annotated floating tag that a release is behind' do
    release('1.0.0')
    command('tag', '--annotate', '-m', 'Major', 'v1')
    command('push', '--quiet', 'origin', 'refs/tags/v1')
    second = release('1.1.0')
    git.move_floating_tags!('1.1.0', %i[major])
    expect(remote_commit('v1')).to eq(second)
  end

  it 'refuses to move a tag that points at no release of its line', :aggregate_failures do
    first = release('1.0.0')
    command('commit', '--quiet', '--allow-empty', '-m', 'Unreleased')
    command('tag', 'v1')
    command('push', '--quiet', 'origin', 'refs/tags/v1')
    unreleased = git.head
    release('1.1.0')

    expect { git.move_floating_tags!('1.1.0', %i[major]) }.to raise_error('Floating tag v1 points at a commit without a v1 release tag; inspect it before moving it.')
    expect(remote_commit('v1')).to eq(unreleased)
    expect(unreleased).not_to eq(first)
  end

  it 'requires the remote release tag at the release commit' do
    release('1.0.0')
    command('commit', '--quiet', '--allow-empty', '-m', 'Later')
    expect { git.move_floating_tags!('1.0.0', kinds) }.to raise_error('Remote release tag v1.0.0 does not point at the release commit.')
  end

  it 'fetches after another run moved a floating tag', :aggregate_failures do
    first = release('1.0.0')
    git.move_floating_tags!('1.0.0', %i[major])
    second = release('1.1.0')
    command('push', '--quiet', '--force', 'origin', "#{second}:refs/tags/v1")

    expect(command('rev-parse', 'v1')).to eq(first)
    git.check_current!
    expect(command('rev-parse', 'v1')).to eq(second)
  end

  it 'still fails when a release tag moved' do
    release('1.0.0')
    command('commit', '--quiet', '--allow-empty', '-m', 'Moved')
    command('push', '--quiet', '--force', 'origin', 'HEAD:refs/tags/v1.0.0', 'HEAD:refs/heads/master')
    expect { git.check_current! }.to raise_error(/Git command failed/)
  end
end
