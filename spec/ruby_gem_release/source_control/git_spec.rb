# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/source_control/git'
require 'ruby-gem-release/source_control/reviewed_git'
require_relative '../../fixtures/signed_tags'
require 'tmpdir'

RSpec.describe RubyGemRelease::SourceControl::Git do
  let(:directory) { Dir.mktmpdir }
  let(:remote) { File.join(directory, 'remote.git') }
  let(:git) { described_class.new(branch: 'master', directory: directory) }
  let(:release) { RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: Date.today) }
  let(:initial) { git.head }

  def checkout
    File.join(directory, 'checkout')
  end

  around do |example|
    original = ENV.to_h
    ENV.delete('SOURCE_COMMIT')
    # Background maintenance and automatic garbage collection in any repository here can race the temporary directory cleanup.
    ENV.update('GIT_CONFIG_COUNT' => '2', 'GIT_CONFIG_KEY_0' => 'maintenance.auto', 'GIT_CONFIG_VALUE_0' => 'false', 'GIT_CONFIG_KEY_1' => 'gc.auto', 'GIT_CONFIG_VALUE_1' => '0')
    command('init', '--bare', '--quiet', '-b', 'master', remote)
    command('init', '--quiet', '-b', 'master', checkout)
    Dir.chdir(checkout) { example.run }
  ensure
    ENV.replace(original)
    FileUtils.remove_entry(directory)
  end

  before do
    git.configure!(name: 'Fixture', email: 'fixture@example.com')
    File.write('version', '1.2.3')
    command('add', '.')
    command('commit', '--quiet', '-m', 'Initial')
    command('remote', 'add', 'origin', remote)
    command('push', '--quiet', '-u', 'origin', 'master')
    initial
  end

  it 'creates its default temporary directory only when release data is first used', :aggregate_failures do
    ENV.delete('RELEASE_DATA_DIR')
    temporary = File.join(directory, 'default')
    allow(Dir).to receive(:mktmpdir).with('ruby-gem-release-git-').and_return(temporary)
    lazy = described_class.new(branch: 'master')
    lazy.head
    expect(Dir).not_to have_received(:mktmpdir)
    lazy.check_clean!
    expect(Dir).to have_received(:mktmpdir).once
  end

  def command(*arguments)
    output, error, status = Open3.capture3('git', *arguments)
    raise error unless status.success?

    output.strip
  end

  def prepare_tag(ctx = release)
    git.stage_changes! { File.write('version', 'release files') }
    git.commit!(ctx)
    git.tag!(ctx)
  end

  it 'requires a version higher than every release in the history of the checkout', :aggregate_failures do
    command('tag', 'v1.2.0')
    command('commit', '--quiet', '--allow-empty', '-m', 'Fix')
    command('tag', 'v1.3.0.rc1')
    command('tag', 'v1')
    command('switch', '--quiet', '-c', 'newer')
    command('commit', '--quiet', '--allow-empty', '-m', 'Next major')
    command('tag', 'v2.0.0')
    command('switch', '--quiet', 'master')

    expect { git.check_newer_version!('1.3.0') }.not_to raise_error
    expect { git.check_newer_version!('1.3.0.rc2') }.not_to raise_error
    expect { git.check_newer_version!('1.3.0.rc1') }.not_to raise_error
    expect { git.check_newer_version!('1.2.0') }.to raise_error(ArgumentError, /not higher than 1\.3\.0\.rc1/)
    expect { git.check_newer_version!('1.2.1') }.to raise_error(ArgumentError, /not higher than 1\.3\.0\.rc1/)
    expect { git.check_newer_version!('1.3.0.beta1') }.to raise_error(ArgumentError, /not higher than 1\.3\.0\.rc1/)
  end

  it 'compares a channel build with the stable releases on the latest commit of the branch', :aggregate_failures do
    source = git.head
    command('commit', '--quiet', '--allow-empty', '-m', 'Release')
    command('tag', 'v1.3.0')
    command('commit', '--quiet', '--allow-empty', '-m', 'Manual prerelease')
    command('tag', 'v2.0.0.rc1')
    command('push', '--quiet', '--tags', 'origin', 'master')
    command('reset', '--quiet', '--hard', source)
    command('tag', '--delete', 'v1.3.0', 'v2.0.0.rc1')

    ENV['RELEASE_CHANNEL'] = 'next'
    expect { git.check_newer_version!('1.4.0', build: '1.4.0.pre.next.1') }.not_to raise_error
    expect { git.check_newer_version!('1.3.0', build: '1.3.0.pre.next.1') }.to raise_error(ArgumentError, /not higher than 1\.3\.0,/)

    command('commit', '--quiet', '--allow-empty', '-m', 'Channel build')
    command('tag', 'v1.3.0.pre.next.1')
    command('reset', '--quiet', '--hard', source)
    expect { git.check_newer_version!('1.3.0', build: '1.3.0.pre.next.1') }.not_to raise_error
  end

  it 'compares no channel build of a tag-only workflow, and finds the highest stable release of the branch', :aggregate_failures do
    tag_only = described_class.new(branch: 'master', branch_updates: :none)
    expect(tag_only.highest_stable_release).to be_nil
    %w[v1.9.0 v1.10.0 v2.0.0.rc1 v2.0.0-next.1].each { |tag| command('tag', tag) }
    command('switch', '--quiet', '-c', 'other')
    command('commit', '--quiet', '--allow-empty', '-m', 'Other')
    command('tag', 'v3.0.0')
    command('switch', '--quiet', 'master')
    expect(tag_only.highest_stable_release).to have_attributes(version: '1.10.0')
    expect(tag_only.highest_stable_release(below: '1.10.0')).to have_attributes(version: '1.9.0')
    ENV['RELEASE_CHANNEL'] = 'next'
    expect { tag_only.check_newer_version!('1.10.0', build: '1.10.0.pre.next.1') }.not_to raise_error
  end

  it 'finds the tags that were released from a commit, and those whose history has it', :aggregate_failures do
    ENV['INPUT_VERSION'] = 'next'
    source = git.head
    expect(git.tags_from(source, 'v*-next.*')).to eq([])
    command('tag', 'v0.1.0-next.1')
    command('commit', '--quiet', '--allow-empty', '-m', 'Prepare release 0.2.0.pre.next.1')
    command('tag', '--annotate', '-m', 'Release', 'v0.2.0-next.1')
    command('tag', 'v0.3.0-next.1')
    command('tag', 'v0.2.0')
    command('commit', '--quiet', '--allow-empty', '-m', 'Later')
    command('tag', 'v0.2.0-next.2')
    expect(git.tags_from(source, 'v*-next.*')).to eq(%w[v0.2.0-next.1])
    tagging_source = described_class.new(branch: 'master', directory: directory, branch_updates: :none, tag_updates: :none)
    expect(tagging_source.tags_from(source, 'v*-next.*')).to eq(%w[v0.1.0-next.1])
    expect(git.tags_with(source, 'v0.2.0*')).to eq(%w[v0.2.0 v0.2.0-next.1 v0.2.0-next.2])
  end

  context 'with release edits' do
    before do
      File.write('notes', 'pending')
      command('add', 'notes')
      command('commit', '--quiet', '-m', 'Notes')
    end

    def edit
      File.write('version', 'release')
      File.delete('notes')
      File.write('added', 'new')
    end

    it 'restores the edited files after a later failure, leaving and listing new files and other changes', :aggregate_failures do
      git.stage_release! { edit }
      File.write('other', 'validation output')

      expect { git.restore_release! }.to output(/Restored the release files.*"added".*"other"/m).to_stderr
      expect(File.read('version')).to eq('1.2.3')
      expect(File.read('notes')).to eq('pending')
      expect(File.read('added')).to eq('new')
      expect(command('status', '--porcelain').lines(chomp: true)).to contain_exactly('?? added', '?? other')
      expect { git.restore_release! }.not_to output.to_stderr
    end

    it 'restores the edited files when preparation fails', :aggregate_failures do
      expect do
        git.stage_release! do
          edit
          raise 'broken'
        end
      end.to raise_error('broken').and output(/Restored the release files/).to_stderr
      expect(File.read('version')).to eq('1.2.3')
      expect(File.read('notes')).to eq('pending')
      expect(File.read('added')).to eq('new')
    end

    it 'keeps the preparation error when restoring fails too' do
      expect do
        git.stage_release! do
          File.write('version', 'release')
          File.write('.git/index.lock', '')
          raise 'broken'
        end
      end.to raise_error('broken').and output(/Restoring the release files failed/).to_stderr
    end

    it 'discards nothing when a later step finds changes that the release did not make', :aggregate_failures do
      git.stage_release! { File.write('version', 'release') }
      File.write('version', 'mine')
      expect { git.stage_release! { nil } }.to raise_error(/commit refused/)
      git.restore_release!
      expect(File.read('version')).to eq('mine')
    end

    it 'discards nothing when the checkout is dirty at capture', :aggregate_failures do
      git.stage_release! { File.write('version', 'release') }
      File.write('version', 'mine')
      expect { git.check_clean! }.to raise_error(/clean checkout/)
      git.restore_release!
      expect(File.read('version')).to eq('mine')
    end

    it 'restores nothing once the release is committed, or a later checkout is clean', :aggregate_failures do
      git.stage_release! { File.write('version', 'release files') }
      git.commit!(release)
      File.write('version', 'later')
      git.restore_release!
      expect(File.read('version')).to eq('later')

      command('checkout', '--quiet', '--', 'version')
      git.stage_release! { File.write('version', 'release again') }
      command('reset', '--quiet', '--hard')
      git.check_clean!
      File.write('version', 'mine')
      git.restore_release!
      expect(File.read('version')).to eq('mine')
    end
  end

  it 'allows a rerun from the source commit of a tagged release commit' do
    source = git.head
    command('commit', '--quiet', '--allow-empty', '-m', 'Release')
    command('tag', 'v1.2.0')
    command('tag', 'v1.3.0')
    command('reset', '--quiet', '--hard', source)

    expect { git.check_newer_version!('1.2.0') }.not_to raise_error
  end

  it 'reads a selected source commit committer timestamp independently of its author date and later commits' do
    ENV.update('GIT_AUTHOR_DATE' => '2000-01-01T00:00:00Z', 'GIT_COMMITTER_DATE' => '2002-03-04T05:06:07Z')
    command('commit', '--quiet', '--allow-empty', '-m', 'Source')
    source = git.head
    ENV['GIT_COMMITTER_DATE'] = '2003-01-01T00:00:00Z'
    command('commit', '--quiet', '--allow-empty', '-m', 'Later')
    expect(git.timestamp(source)).to eq(Time.utc(2002, 3, 4, 5, 6, 7).to_i.to_s)
  end

  it 'pushes the exact release commit and tag, then only the next commit', :aggregate_failures do
    allow(Open3).to receive(:capture3).and_call_original
    prepare_tag
    release_commit = git.head
    git.push!(release)
    expect(Open3).to have_received(:capture3).with('git', 'push', '--atomic', 'origin', 'HEAD:refs/heads/master', 'refs/tags/v1.2.3')
    expect(command('--git-dir', remote, 'rev-parse', 'master')).to eq(release_commit)
    expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3')).to eq(release_commit)
    expect(File).to exist(File.join(directory, 'release.bundle'))
    git.stage_changes! { File.write('version', '1.2.4') }
    git.commit_next!(release.with_next_version('1.2.4'))
    expect(command('log', '-1', '--format=%s')).to eq('Prepare next development iteration, 1.2.4')
    git.push!
    expect(command('--git-dir', remote, 'rev-parse', 'master')).to eq(git.head)
    expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3')).to eq(release_commit)
  end

  context 'with a branch other than the default branch' do
    def stable
      @stable ||= described_class.new(branch: '1-2-stable', directory: directory)
    end

    before do
      ENV['DEFAULT_BRANCH'] = 'master'
      command('switch', '--quiet', '-c', '1-2-stable')
      command('push', '--quiet', '-u', 'origin', '1-2-stable')
    end

    it 'pushes the release, its tag, and the next commit to that branch only', :aggregate_failures do
      stable.stage_changes! { File.write('version', 'release files') }
      stable.commit!(release)
      stable.tag!(release)
      release_commit = stable.head
      stable.push!(release)
      stable.stage_changes! { File.write('version', '1.2.4') }
      stable.commit_next!(release.with_next_version('1.2.4'))
      stable.push!
      expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3')).to eq(release_commit)
      expect(command('--git-dir', remote, 'rev-parse', '1-2-stable')).to eq(stable.head)
      expect(command('--git-dir', remote, 'rev-parse', 'master')).to eq(initial)
    end

    it 'names the branch when it advanced, before tagging and when checked', :aggregate_failures do
      command('commit', '--quiet', '--allow-empty', '-m', 'Backport')
      command('push', '--quiet', 'origin', '1-2-stable')
      command('reset', '--quiet', '--hard', initial)
      expect { stable.check_current! }.to raise_error('Branch 1-2-stable advanced; start a new release')
      stable.commit!(release)
      expect { stable.tag!(release) }.to raise_error('Branch 1-2-stable advanced; start a new release')
      expect { git.check_current!(expected: 'other') }.to raise_error('Default branch advanced; start a new release')
    end
  end

  it 'rejects build mutations before creating a tag' do
    git.commit!(release)
    File.write('generated', 'unexpected build mutation')
    expect { git.tag!(release) }.to raise_error(/build changed the working tree/)
  end

  it 'rejects a concurrently advanced remote before tagging' do
    git.commit!(release)
    advance_remote
    expect { git.tag!(release) }.to raise_error(/branch advanced/)
  end

  it 'rejects a concurrently advanced remote after tagging and before pushing' do
    prepare_tag
    advance_remote
    expect { git.push! }.to raise_error(/branch advanced/)
  end

  it 'reuses matching tags and does not repeat completed pushes' do
    prepare_tag
    released = git.head
    git.tag!(release)
    git.push!
    allow(Open3).to receive(:capture3).and_call_original
    git.push!
    expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3')).to eq(released)
    expect(Open3).not_to have_received(:capture3).with('git', 'push', any_args)
  end

  context 'with a prerelease channel' do
    def channel_release
      release.with_version('1.2.3.pre.next.1')
    end

    before { ENV.update('INPUT_VERSION' => 'next', 'SOURCE_COMMIT' => initial) }

    it 'tags in SemVer form and pushes only the tag, never the branch, even after the branch moved on', :aggregate_failures do
      advance_remote
      allow(Open3).to receive(:capture3).and_call_original
      prepare_tag(channel_release)
      released = git.head
      git.push!(channel_release)
      expect(Open3).to have_received(:capture3).with('git', 'push', 'origin', 'refs/tags/v1.2.3-next.1')
      expect(Open3).not_to have_received(:capture3).with('git', 'push', any_args, including('HEAD:refs/heads/master'))
      expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3-next.1^{commit}')).to eq(released)
      expect(command('--git-dir', remote, 'log', '--format=%s', '-1', 'master')).to eq('Concurrent')
      expect(git.parents(released)).to eq([initial])
      expect(git.tag_commits('v1.2.3-next.*')).to eq('v1.2.3-next.1' => released)
    end

    it 'commits the build-only change detached, leaving the checked-out branch where it was', :aggregate_failures do
      prepare_tag(channel_release)
      expect(command('rev-parse', 'master')).to eq(initial)
      _output, _error, status = Open3.capture3('git', 'symbolic-ref', '-q', 'HEAD')
      expect(status.exitstatus).to eq(1)
      expect(git.parents(git.head)).to eq([initial])
    end

    it 'does not push again on a rerun and reuses the tagged release commit for the same tree', :aggregate_failures do
      prepare_tag(channel_release)
      released = git.head
      git.push!(channel_release)
      command('switch', '--detach', initial)
      git.stage_changes! { File.write('version', 'release files') }
      git.commit!(channel_release)
      git.tag!(channel_release)
      allow(Open3).to receive(:capture3).and_call_original
      git.push!(channel_release)
      expect(git.head).to eq(released)
      expect(Open3).not_to have_received(:capture3).with('git', 'push', any_args)
    end

    it 'finds whether a build includes a commit, and refuses to push a version that is not of the channel', :aggregate_failures do
      prepare_tag(channel_release)
      expect([git.contains?(git.head, initial), git.contains?(initial, git.head)]).to eq([true, false])
      expect { git.push!(release) }.to raise_error(ArgumentError, 'version 1.2.3 is not a next prerelease version')
    end

    it 'does not push the prerelease tag when the stable version was released meanwhile', :aggregate_failures do
      prepare_tag(channel_release)
      command('push', '--quiet', 'origin', "#{initial}:refs/tags/v1.2.3")
      expect { git.push!(channel_release) }.to raise_error('Version 1.2.3 was released meanwhile as v1.2.3, so the v1.2.3-next.1 prerelease is stale and was not published')
      expect(command('ls-remote', '--tags', 'origin', 'v1.2.3-next.1')).to eq('')
    end

    it 'pushes the prerelease tag of a tag-only workflow after such a release' do
      tag_only = described_class.new(branch: 'master', directory: directory, branch_updates: :none)
      tag_only.stage_changes! { File.write('version', 'release files') }
      tag_only.commit!(channel_release)
      tag_only.tag!(channel_release)
      command('push', '--quiet', 'origin', "#{initial}:refs/tags/v1.2.3")
      tag_only.push!(channel_release)
      expect(command('ls-remote', '--tags', 'origin', 'v1.2.3-next.1')).to include(tag_only.head)
    end

    it 'fails clearly when another run pushed the same tag first, leaving it unchanged', :aggregate_failures do
      prepare_tag(channel_release)
      other = File.join(directory, 'other')
      command('clone', '--quiet', remote, other)
      Dir.chdir(other) do
        command('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', 'commit', '--quiet', '--allow-empty', '-m', 'Other build')
        command('tag', 'v1.2.3-next.1')
        command('push', '--quiet', 'origin', 'v1.2.3-next.1')
      end
      taken = command('--git-dir', remote, 'rev-parse', 'v1.2.3-next.1')
      expect { git.push!(channel_release) }.to raise_error(/Prerelease tag v1.2.3-next.1 already exists at another commit; another run took this number, so start a new run/)
      expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3-next.1')).to eq(taken)
    end

    it 'explains a rejected tag push' do
      prepare_tag(channel_release)
      allow(Open3).to receive(:capture3).and_call_original
      allow(Open3).to receive(:capture3).with('git', 'push', 'origin', 'refs/tags/v1.2.3-next.1').and_return(['', '! [rejected] (already exists)', instance_double(Process::Status, success?: false)])
      expect { git.push!(channel_release) }.to raise_error(/Pushing prerelease tag v1.2.3-next.1 was rejected; if another run created it meanwhile, start a new run. .*already exists/)
    end

    it 'fails when the source commit is no longer on the branch' do
      prepare_tag(channel_release)
      other = File.join(directory, 'other')
      command('clone', '--quiet', remote, other)
      Dir.chdir(other) do
        command('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', 'commit', '--quiet', '--amend', '--allow-empty', '-m', 'Rewritten')
        command('push', '--quiet', '--force', 'origin', 'master')
      end
      expect { git.push!(channel_release) }.to raise_error('The source commit is no longer on master; start a new prerelease')
    end
  end

  context 'with branch_updates: :none' do
    let(:git) { described_class.new(branch: 'master', directory: directory, branch_updates: :none) }

    before { ENV['SOURCE_COMMIT'] = initial }

    def commit_release(selected = release)
      git.stage_changes! { File.write('version', "released #{selected.version}") }
      git.commit!(selected)
    end

    def prepare(version = '1.2.3')
      selected = release.with_version(version)
      commit_release(selected)
      git.tag!(selected)
      selected
    end

    def advance
      command('switch', '--quiet', 'master')
      command('commit', '--quiet', '--allow-empty', '-m', 'Later')
      command('push', '--quiet', 'origin', 'master')
      command('switch', '--quiet', '--detach', 'v1.2.3')
    end

    it 'pushes only the tag, also after the branch moved, and leaves the checked-out branch alone', :aggregate_failures do
      selected = prepare
      advance
      moved = command('rev-parse', 'origin/master')
      2.times { git.push!(selected) }
      expect(command('--git-dir', remote, 'rev-parse', 'master')).to eq(moved)
      expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3^')).to eq(initial)
      expect(command('log', '-1', '--format=%B', 'v1.2.3')).to end_with('Branch-Updates: none')
    end

    it 'stops before publication when another run took the tag', :aggregate_failures do
      commit_release
      command('push', '--quiet', 'origin', "#{initial}:refs/tags/v1.2.3")
      expect { git.tag!(release) }.to raise_error(/v1\.2\.3 already exists for another build; another run created it meanwhile/)
    end

    it 'never moves a tag that another run pushed after the checks', :aggregate_failures do
      selected = prepare
      command('push', '--quiet', 'origin', "#{initial}:refs/tags/v1.2.3")
      expect { git.push!(selected) }.to raise_error(/already exists for another build/)
      expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3')).to eq(initial)
    end

    it 'stops when the source commit is no longer on the branch' do
      commit_release
      other = command('commit-tree', '-m', 'Rewritten', "#{initial}^{tree}")
      command('push', '--quiet', '--force', 'origin', "#{other}:refs/heads/master")
      expect { git.tag!(release) }.to raise_error(/must be on the remote branch master/)
    end

    it 'tells how to remove a tag that only the checkout has' do
      2.times { |number| command('commit', '--quiet', '--allow-empty', '-m', "Other #{number}") }
      command('tag', 'v1.2.3')
      command('reset', '--quiet', '--hard', initial)
      expect { git.check_newer_version!('1.2.3') }.to raise_error(ArgumentError, /only in this checkout.*`git tag --delete v1\.2\.3`/)
    end

    it 'names the highest stable version released from a commit', :aggregate_failures do
      expect(git.release_from(initial)).to be_nil
      %w[1.2.3 1.3.0 1.4.0.rc1].each do |version|
        command('switch', '--quiet', '--detach', initial)
        prepare(version)
      end
      expect(git.release_from(initial).version).to eq('1.3.0')
    end

    it 'accepts only known settings' do
      expect { described_class.new(branch: 'master', branch_updates: true) }.to raise_error(ArgumentError, 'branch_updates must be :push, :pull_request, or :none')
    end
  end

  context 'with tag_updates: :none' do
    let(:git) { described_class.new(branch: 'master', directory: directory, branch_updates: :none, tag_updates: :none) }

    before { ENV['SOURCE_COMMIT'] = initial }

    it 'tags and pushes the source commit without a commit of its own', :aggregate_failures do
      expect(git.commit!(release)).to eq(initial)
      git.tag!(release)
      2.times { git.push!(release) }
      expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3', 'master')).to eq("#{initial}\n#{initial}")
    end

    it 'names every changed or new file, except ignored ones, and commits none', :aggregate_failures do
      File.write('.git/info/exclude', "ignored\n")
      File.write('ignored', 'Local.')
      expect { git.check_unchanged! }.not_to raise_error
      File.write('version', 'changed')
      File.write('added', 'new')
      message = /\Atag_updates: :none releases the source commit as it is, but these files changed:\n   M "version"\n  \?\? "added"\nCommit the changes before the release, or ignore generated files\.\z/
      expect { git.check_unchanged! }.to raise_error(ArgumentError, message)
      expect { git.commit!(release) }.to raise_error(ArgumentError, message)
      expect(git.head).to eq(initial)
    end

    it 'finds only releases that tag the commit itself', :aggregate_failures do
      command('commit', '--quiet', '--allow-empty', '-m', "Prepare release 1.3.0\n\nBranch-Updates: none")
      command('tag', 'v1.3.0')
      command('switch', '--quiet', '--detach', initial)
      expect(git.release_from(initial)).to be_nil
      command('tag', 'v1.2.3')
      expect(git.release_from(initial).version).to eq('1.2.3')
    end

    it 'accepts only known settings, and needs a branch that does not change', :aggregate_failures do
      expect { described_class.new(branch: 'master', tag_updates: 'none') }.to raise_error(ArgumentError, 'tag_updates must be :commit or :none')
      %i[push pull_request].each do |setting|
        expect { described_class.new(branch: 'master', branch_updates: setting, tag_updates: :none) }
          .to raise_error(ArgumentError, 'tag_updates: :none releases the source commit as it is, so branch_updates must be :none')
      end
    end
  end

  context 'with release notes for the tag' do
    def notes
      "## What's Changed\r\n\n* Add a feature by @dev\n\n# Not a comment\n"
    end

    def tag_with_notes(value = notes)
      git.stage_changes! { File.write('version', 'release files') }
      git.commit!(release)
      git.tag!(release, notes: value)
    end

    it 'annotates the tag with the notes after a release subject and reads them back exactly', :aggregate_failures do
      tag_with_notes
      expect(command('cat-file', '-t', 'v1.2.3')).to eq('tag')
      expect(command('tag', '-l', '--format=%(contents)', 'v1.2.3')).to eq("Release 1.2.3.\n\n## What's Changed\n\n* Add a feature by @dev\n\n# Not a comment")
      expect(git.release_notes('1.2.3')).to eq("## What's Changed\n\n* Add a feature by @dev\n\n# Not a comment")
      expect(command('rev-parse', 'v1.2.3^{commit}')).to eq(git.head)
    end

    it 'reads the notes from a pushed tag in a fresh clone, and reuses the tag only with the same notes', :aggregate_failures do
      tag_with_notes
      git.push!(release)
      command('tag', '-d', 'v1.2.3')
      git.fetch!
      expect(git.release_notes('1.2.3')).to eq("## What's Changed\n\n* Add a feature by @dev\n\n# Not a comment")
      expect { git.tag!(release, notes: notes) }.not_to raise_error
      expect { git.tag!(release, notes: 'Other notes.') }.to raise_error(RuntimeError, 'Release tag v1.2.3 keeps different release notes')
    end

    it 'finds no notes without a tag, on a lightweight tag, or under another message', :aggregate_failures do
      expect(git.release_notes('1.2.3')).to be_nil
      prepare_tag
      expect(command('cat-file', '-t', 'v1.2.3')).to eq('commit')
      expect(git.release_notes('1.2.3')).to be_nil
      expect { git.tag!(release, notes: notes) }.to raise_error(RuntimeError, 'Release tag v1.2.3 keeps no release notes')
      command('tag', '-f', '-a', '-m', 'Release 1.2.3.', 'v1.2.3')
      expect(git.release_notes('1.2.3')).to be_nil
      command('tag', '-f', '-a', '-m', "Version 1.2.3\n\nNotes", 'v1.2.3')
      expect(git.release_notes('1.2.3')).to be_nil
    end

    it 'refuses to reuse a tag that keeps notes for a release without them' do
      tag_with_notes
      expect { git.tag!(release) }.to raise_error(RuntimeError, 'Release tag v1.2.3 keeps release notes, but this release has none to keep')
    end

    context 'when Git signs tags' do
      include_context 'with trusted SSH signatures'

      it 'reads the notes without the signature' do
        command('config', 'tag.gpgSign', 'true')
        tag_with_notes
        expect(command('cat-file', 'tag', 'v1.2.3')).to include('-----BEGIN SSH SIGNATURE-----')
        expect(git.release_notes('1.2.3')).to eq("## What's Changed\n\n* Add a feature by @dev\n\n# Not a comment")
      end
    end

    it 'rejects empty notes before tagging' do
      expect { tag_with_notes(" \n") }.to raise_error(ArgumentError, 'release notes for the tag must be a nonempty string')
      expect(git.tag_commit('1.2.3')).to be_nil
    end
  end

  it 'reuses an immutable release commit only when repeated preparation produces its exact tree' do
    prepare_tag
    released = git.head
    git.push!
    command('switch', '--detach', initial)
    expect { git.check_current!(allow_ancestor: true) }.not_to raise_error
    expect { git.check_current! }.to raise_error(/branch advanced/)
    2.times { git.stage_changes! { File.write('version', 'release files') } }
    git.commit!(release)
    expect(git.head).to eq(released)
    expect(command('status', '--porcelain')).to eq('')
    command('switch', '--detach', initial)
    git.stage_changes! { File.write('version', 'different contents') }
    expect { git.commit!(release) }.to raise_error(/differs from the intended tree/)
    expect(git.tag_commit(release.version)).to eq(released)
  end

  it 'rejects a conflicting tag without changing it' do
    prepare_tag
    released = git.head
    File.write('version', 'another release')
    command('commit', '--quiet', '-am', 'Conflicting release')
    git = described_class.new(branch: 'master', directory: directory)
    expect { git.tag!(release) }.to raise_error(/tag already exists at another commit/)
    expect(command('rev-parse', 'v1.2.3')).to eq(released)
  end

  it 'refuses to tag another commit than the release commit' do
    git.stage_changes! { File.write('version', 'release files') }
    git.commit!(release)
    released = git.head
    command('commit', '--quiet', '--allow-empty', '-m', 'More')
    expect { git.tag!(release) }.to raise_error(/A command or a hook moved HEAD from #{released[0, 7]}, which is the last commit of this release, to #{git.head[0, 7]}\. Do not commit or reset in hooks\./)
    expect(command('tag')).to eq('')
  end

  it 'refuses to push when a commit follows the release commit' do
    prepare_tag
    command('commit', '--quiet', '--allow-empty', '-m', 'More')
    expect { git.push! }.to raise_error(/A command or a hook moved HEAD/)
    expect(command('ls-remote', 'origin')).not_to include('v1.2.3')
  end

  it 'refuses to push a tag that moved from the release commit' do
    prepare_tag
    command('tag', '--force', 'v1.2.3', initial)
    expect { git.push! }.to raise_error("A command or a hook moved the tag v1.2.3 to #{initial[0, 7]}, but the release is #{git.head[0, 7]}.")
    expect(command('ls-remote', 'origin')).not_to include('v1.2.3')
  end

  it 'compares with the release tag in a new process, and with nothing before there is one', :aggregate_failures do
    expect { git.check_release_commit!(release) }.not_to raise_error
    prepare_tag
    command('commit', '--quiet', '--allow-empty', '-m', 'More')
    expect { described_class.new(branch: 'master', directory: directory).check_release_commit!(release) }.to raise_error(/moved HEAD/)
  end

  it 'commits a release only on its source commit', :aggregate_failures do
    ENV['SOURCE_COMMIT'] = initial
    command('commit', '--quiet', '--allow-empty', '-m', 'More')
    expect { git.commit!(release) }.to raise_error(/moved HEAD from #{initial[0, 7]}, which is the source commit of this release/)
    expect(command('log', '-1', '--format=%s')).to eq('More')
  end

  it 'reuses a pushed development commit for the next prerelease' do
    candidate = release.with_version('1.3.0.rc1')
    prepare_tag(candidate)
    released = git.head
    git.push!
    next_release = candidate.with_next_version('1.3.0.rc2')
    git.stage_changes! { File.write('version', '1.3.0.rc2') }
    git.commit_next!(next_release)
    iteration = git.head
    git.push!
    command('switch', '--detach', released)
    resumed = described_class.new(branch: 'master', directory: directory)
    resumed.stage_changes! { File.write('version', '1.3.0.rc2') }
    resumed.commit_next!(next_release)
    expect(resumed.head).to eq(iteration)
  end

  it 'reuses a pushed development commit only when the intended version and entire tree match' do
    prepare_tag
    released = git.head
    git.push!
    next_release = release.with_next_version('1.2.4')
    git.stage_changes! { File.write('version', '1.2.4') }
    git.commit_next!(next_release)
    iteration = git.head
    git.push!
    command('switch', '--detach', released)
    resumed = described_class.new(branch: 'master', directory: directory)
    resumed.stage_changes! { File.write('version', '1.2.4') }
    resumed.commit_next!(next_release)
    resumed.push!
    expect(resumed.head).to eq(iteration)
    expect(command('status', '--porcelain')).to eq('')
    command('switch', '--detach', released)
    resumed = described_class.new(branch: 'master', directory: directory)
    resumed.stage_changes! { File.write('version', 'different contents') }
    expect { resumed.commit_next!(next_release) }.to raise_error(/differs from the intended changes/)
    expect(resumed.head).to eq(released)
  end

  it 'does not rewind a branch that already contains the release' do
    prepare_tag
    released = git.head
    git.push!
    advance_remote
    advanced = command('--git-dir', remote, 'rev-parse', 'master')
    git.push!(release)
    expect(command('--git-dir', remote, 'rev-parse', 'master')).to eq(advanced)
    expect(command('--git-dir', remote, 'rev-parse', 'v1.2.3')).to eq(released)
  end

  it 'rejects a concurrent update before pushing the next development iteration commit' do
    prepare_tag
    git.push!
    git.stage_changes! { File.write('version', '1.2.4') }
    git.commit_next!(release.with_next_version('1.2.4'))
    advance_remote
    expect { git.push! }.to raise_error(/branch advanced/)
  end

  it 'rejects next development iteration callbacks with no changes' do
    expect { git.commit_next!(release.with_next_version('1.2.4')) }.to raise_error(/did not change any files/)
  end

  it 'rejects a missing iteration version before staging or committing', :aggregate_failures do
    File.write('version', '1.2.4')
    expect { git.commit_next!(release) }.to raise_error(ArgumentError, /iteration version is required/)
    expect(git.head).to eq(initial)
    expect(command('diff', '--cached', '--name-only')).to eq('')
  end

  it 'rejects existing staged and unstaged tracked changes at preflight', :aggregate_failures do
    File.write('version', 'unexpected')
    expect { git.check_clean! }.to raise_error(/clean checkout.*\n  .M "version"/)
    command('add', 'version')
    expect { git.check_clean! }.to raise_error(/clean checkout.*\n  M. "version"/)
    expect(git.head).to eq(initial)
  end

  it 'stages only callback edits, including unusual paths, additions, renames, and deletions', :aggregate_failures do
    paths = ['README.md', "line\nbreak", ':glob', '-option']
    git.stage_changes! do
      paths.each { |path| File.write(path, 'custom release edit') }
      command('mv', 'version', 'renamed version')
    end
    git.commit!(release)
    expect(command('ls-tree', '-rz', '--name-only', 'HEAD').split("\0")).to contain_exactly(*paths, 'renamed version')
    git.stage_changes! { File.delete('renamed version') }
    git.commit_next!(release.with_next_version('1.2.4'))
    expect(command('ls-tree', '-rz', '--name-only', 'HEAD').split("\0")).to match_array(paths)
  end

  it 'never stages or commits unrelated late files', :aggregate_failures do
    git.stage_changes! { File.write('version', 'release edit') }
    File.write('unrelated', 'late output')
    expect { git.stage_changes! { raise 'must not run another callback over unexpected changes' } }.to raise_error(/commit refused.*"unrelated"/m)
    expect { git.commit!(release) }.to raise_error(/commit refused.*"unrelated"/m)
    expect(command('diff', '--cached', '--name-only')).to eq('version')
    expect(git.head).to eq(initial)
  end

  it 'names the gitignore lines for unignored Ruby setup output and folds its directories', :aggregate_failures do
    FileUtils.mkdir_p(['.bundle', 'vendor/bundle/ruby/4.0.0/gems/rake-13.3.0', 'gemfiles'])
    File.write('.bundle/config', "BUNDLE_PATH: vendor/bundle\n")
    30.times { |index| File.write("vendor/bundle/ruby/4.0.0/gems/rake-13.3.0/file#{index}.rb", '') }
    File.write('Gemfile.lock', 'lock')
    File.write('gemfiles/release.gemfile.lock', 'lock')
    expect { git.check_clean! }.to raise_error(RuntimeError) { |error|
      expect(error.message).to include('(4 paths):', '  ?? ".bundle/"', '  ?? "vendor/bundle/"', '  ?? "Gemfile.lock"')
      expect(error.message).not_to include('rake-13.3.0')
      expect(error.message).to end_with(
        "Ruby setup wrote these into the checkout; add them to .gitignore (or commit the lockfile):\n  /vendor/bundle/\n  /.bundle/\n  /Gemfile.lock\n  /gemfiles/release.gemfile.lock"
      )
    }
  end

  it 'omits the lockfile advice without an untracked lockfile and the hint for other files', :aggregate_failures do
    FileUtils.mkdir_p('vendor/bundle')
    File.write('vendor/bundle/generated.rb', 'dependency')
    expect { git.check_clean! }.to raise_error(%r{add them to \.gitignore:\n  /vendor/bundle/\z})
    FileUtils.rm_rf('vendor')
    File.write('notes.txt', 'unexpected')
    expect { git.check_clean! }.to raise_error(RuntimeError) { |error| expect(error.message).not_to include('Ruby setup') }
  end

  it 'permits ignored dependency output without staging it in release preparation' do
    File.write('.gitignore', ".bundle/\nvendor/bundle/\n")
    command('add', '.gitignore')
    command('commit', '--quiet', '-m', 'Ignore dependencies')
    FileUtils.mkdir_p('.bundle')
    FileUtils.mkdir_p('vendor/bundle')
    File.write('.bundle/config', "BUNDLE_PATH: vendor/bundle\n")
    File.write('vendor/bundle/generated.rb', 'dependency')
    expect { git.check_clean! }.not_to raise_error
    git.stage_changes! { File.write('version', 'release edit') }
    git.commit!(release)
    expect(command('show', '--format=', '--name-only', 'HEAD')).to eq('version')
    expect(command('ls-files', '.bundle', 'vendor/bundle')).to eq('')
    expect(command('status', '--porcelain')).to eq('')
  end

  it 'rejects unrelated late index changes without disturbing them', :aggregate_failures do
    git.stage_changes! { File.write('version', 'release edit') }
    File.write('unrelated', 'late output')
    command('add', 'unrelated')
    expect { git.commit!(release) }.to raise_error(/commit refused/)
    expect(command('diff', '--cached', '--name-only').lines.map(&:strip)).to contain_exactly('unrelated', 'version')
    expect(git.head).to eq(initial)
  end

  it 'requires preparation staging instead of staging at publication', :aggregate_failures do
    File.write('version', 'release edit')
    expect { git.commit!(release) }.to raise_error(/stage_changes! during preparation/)
    expect(command('diff', '--cached', '--name-only')).to eq('')
    expect(git.head).to eq(initial)
  end

  it 'rejects late modifications to an already prepared tracked file', :aggregate_failures do
    git.stage_changes! { File.write('version', 'release edit') }
    File.write('version', 'late tracked edit')
    expect { git.commit!(release) }.to raise_error(/commit refused/)
    expect(command('show', ':version')).to eq('release edit')
    expect(git.head).to eq(initial)
  end

  it 'commits custom version, changelog, and README preparation across Git instances', :aggregate_failures do
    git.stage_changes! do
      File.write('version', '2.0.0')
      File.write('CHANGELOG.md', 'custom release notes')
      File.write('README.md', 'custom version callback edit')
    end
    described_class.new(branch: 'master', directory: directory).commit!(release)
    expect(command('show', '--format=', '--name-only', 'HEAD').lines.map(&:strip)).to contain_exactly('version', 'CHANGELOG.md', 'README.md')
    expect(command('status', '--porcelain')).to eq('')
  end

  it 'rejects a discarded preparation index even when the checkout is clean' do
    git.stage_changes! { File.write('version', 'release edit') }
    command('restore', '--source=HEAD', '--staged', '--worktree', 'version')
    expect { git.commit!(release) }.to raise_error(/commit refused/)
  end

  context 'with reviewed source' do
    let(:git) { RubyGemRelease::SourceControl::ReviewedGit.new(branch: 'master', branches: ['master'], directory: directory) }

    include_context 'with trusted SSH signatures'

    def reviewed_tag(signed: true, publish: true)
      command('tag', signed ? '-s' : '-a', '-m', 'Reviewed release', 'v1.2.3')
      command('push', '--quiet', 'origin', 'refs/tags/v1.2.3') if publish
    end

    it 'verifies and preserves an existing signed source without changing refs' do
      reviewed_tag
      refs = command('show-ref')
      2.times { git.preserve!(release, expected: initial) }
      expect(command('show-ref')).to eq(refs)
      expect(git.head).to eq(initial)
      expect(File).to exist(File.join(directory, 'release.bundle'))
    end

    it 'requires an already-published tag and a valid signature' do
      reviewed_tag(publish: false)
      expect { git.verify!(release) }.to raise_error(/exact existing remote tag/)
      command('tag', '-d', 'v1.2.3')
      reviewed_tag(signed: false)
      expect { git.verify!(release) }.to raise_error(/Git command failed/)
    end

    it 'rejects tag objects with different annotations even when they point to the same commit' do
      reviewed_tag
      command('tag', '-d', 'v1.2.3')
      command('tag', '-s', '-m', 'Different annotation', 'v1.2.3')
      expect { git.verify!(release) }.to raise_error(/would clobber existing tag/)
    end

    it 'rejects missing tags, changed captured commits, and source changes' do
      expect { git.verify!(release) }.to raise_error(/existing tag at the checkout/)
      reviewed_tag
      expect { git.verify!(release, expected: '0' * 40) }.to raise_error(/captured source commit/)
      File.write('version', 'changed')
      expect { git.verify!(release) }.to raise_error(/clean checkout/)
    end

    it 'wraps Git without exposing operations that stage, commit, tag, fetch, or push', :aggregate_failures do
      expect(RubyGemRelease::SourceControl::ReviewedGit.superclass).to eq(Object)
      %i[stage_changes! commit! commit_next! tag! push! fetch! write_bundle].each { |operation| expect(git).not_to respond_to(operation) }
      expect(git.head).to eq(initial)
      expect(git.timestamp(initial)).to eq(command('show', '-s', '--format=%ct', initial).strip)
    end

    it 'rejects missing or invalid allowed branches' do
      expect { RubyGemRelease::SourceControl::ReviewedGit.new(branch: 'master', branches: [], directory: directory) }.to raise_error(ArgumentError, /nonempty array/)
      expect { RubyGemRelease::SourceControl::ReviewedGit.new(branch: 'master', branches: ['bad..name'], directory: directory) }.to raise_error(/Git command failed/)
    end

    it 'rejects branch advancement and unapproved source refs' do
      reviewed_tag
      expect { git.check_branch!(ref: 'refs/heads/other') }.to raise_error(/explicitly allowed branch/)
      advance_remote
      expect { git.verify!(release) }.to raise_error(/branch advanced/)
      expect { git.check_current!(expected: initial, allow_ancestor: true) }.to raise_error(/branch advanced/)
    end
  end

  def advance_remote
    other = File.join(directory, 'other')
    command('clone', '--quiet', remote, other)
    Dir.chdir(other) do
      command('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', 'commit', '--quiet', '--allow-empty', '-m', 'Concurrent')
      command('push', '--quiet')
    end
  end
end
