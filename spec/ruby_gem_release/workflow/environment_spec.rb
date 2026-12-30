# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/environment'
require 'tmpdir'
require 'json'

RSpec.describe RubyGemRelease::Workflow::Environment do
  let(:directory) { Dir.mktmpdir }
  let(:environment_file) { File.join(directory, 'environment') }
  let(:git) do
    instance_double(RubyGemRelease::SourceControl::Git, configure!: nil, check_clean!: nil, check_current!: nil,
                                                        stage_changes!: nil, head: 'initial-commit', timestamp: '1794054896')
  end

  around do |example|
    original = ENV.to_h
    ENV.update('GITHUB_ACTIONS' => 'true', 'GITHUB_ENV' => environment_file, 'INPUT_VERSION' => '', 'GITHUB_REF' => 'refs/heads/master', 'DEFAULT_BRANCH' => 'master', 'RUNNER_TEMP' => directory)
    ENV.delete('GEMSPEC_PATH')
    ENV.delete('INPUT_GEMSPEC_PATH')
    ENV.delete('TZ')
    ENV.delete('SOURCE_DATE_EPOCH')
    Dir.chdir(directory) { example.run }
  ensure
    ENV.replace(original)
    FileUtils.remove_entry(directory)
  end

  before do
    File.write('fixture.gemspec', "require_relative 'version'\nGem::Specification.new { |spec| spec.name = 'fixture'; spec.version = VERSION }\n")
    File.write('version.rb', "VERSION = '1.2.3'\n")
    File.write(environment_file, '')
    allow(RubyGemRelease::SourceControl::Git).to receive(:new).and_return(git)
    http = instance_double(Net::HTTP)
    response = instance_double(Net::HTTPResponse, code: '404')
    allow(Net::HTTP).to receive(:start).with('rubygems.org', 443, use_ssl: true, open_timeout: 10, read_timeout: 30, max_retries: 0).and_yield(http)
    allow(http).to receive(:get).and_return(response)
  end

  it 'retains the initial version while resolving callback edits', :aggregate_failures do
    described_class.new.capture!
    File.write('version.rb', "VERSION = '2.0.0'\n")
    described_class.new.resolve!
    expect(File.read(environment_file)).to include("GEMSPEC_VERSION=1.2.3\n", "RELEASE_VERSION=2.0.0\n", "SOURCE_COMMIT=initial-commit\n")
  end

  it 'needs a version for a tag-only release, unless commits or a channel choose it', :aggregate_failures do
    allow(git).to receive_messages(tag_commit: nil, tag_commits: {}, tags_from: [], tags_with: [], highest_stable_release: nil, release_from: nil)
    message = 'a tag-only release needs an explicit version, because the branch does not keep the released version; give the version to release'
    expect { described_class.new(branch_updates: :none).capture! }.to raise_error(ArgumentError, message)
    expect(File.read(environment_file)).to eq('')
    ENV['INPUT_VERSION'] = 'next'
    expect { described_class.new(branch_updates: :none, channels: ['next']).capture! }.not_to raise_error
    ENV['INPUT_VERSION'] = '1.4.0'
    expect { described_class.new(branch_updates: :none).capture! }.not_to raise_error
    expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(branch_updates: :none)).at_least(:once)
  end

  it 'refuses the commit input for a release that starts at the head of its branch, before it touches the checkout', :aggregate_failures do
    ENV.update('INPUT_COMMIT' => 'a' * 40, 'INPUT_VERSION' => '1.4.0')
    message = 'the commit input needs a tag-only release or a channel build; any other release starts at the head of its branch'
    [{ branch_updates: :push }, { branch_updates: :pull_request }, { branch_updates: :push, semantic: true }, { source: git }].each do |options|
      expect { described_class.new(**options).capture! }.to raise_error(ArgumentError, message)
    end
    expect(RubyGemRelease::SourceControl::Git).not_to have_received(:new)
    expect(git).not_to have_received(:configure!)
    expect(File.read(environment_file)).to eq('')
  end

  it 'accepts the commit input for a tag-only release and a channel build, and an empty one for any release', :aggregate_failures do
    allow(git).to receive_messages(tag_commit: nil, tag_commits: {}, tags_from: [], tags_with: [], highest_stable_release: nil, release_from: nil)
    ENV.update('INPUT_COMMIT' => 'a' * 40, 'INPUT_VERSION' => '1.4.0')
    expect { described_class.new(branch_updates: :none).capture! }.not_to raise_error
    expect(File.read(environment_file)).to include("INPUT_COMMIT=#{'a' * 40}\n")
    File.write(environment_file, '')
    ENV['INPUT_VERSION'] = 'next'
    expect { described_class.new(channels: ['next']).capture! }.not_to raise_error
    ENV.update('INPUT_COMMIT' => '', 'INPUT_VERSION' => '1.4.0')
    File.write(environment_file, '')
    expect { described_class.new.capture! }.not_to raise_error
    expect(File.readlines(environment_file)).to include("INPUT_COMMIT=\n")
  end

  it 'finishes the release that a tag-only semantic release already made from the commit, unless a version is given', :aggregate_failures do
    release = instance_double(RubyGemRelease::SourceControl::ReleaseHistory::Release, version: '1.1.0', commit: 'tagged')
    allow(git).to receive(:release_from).with('initial-commit', version: nil).and_return(release)
    allow(git).to receive(:release_from).with('initial-commit', version: '1.4.0').and_return(nil)
    allow(git).to receive(:timestamp).with('tagged').and_return('1767225600')
    environment = described_class.new(branch_updates: :none, semantic: true)
    environment.capture!
    expect(File.read(environment_file)).to include("RELEASE_FINISH_VERSION=1.1.0\n", "RELEASE_DATE=2026-01-01\n")
    ENV['INPUT_VERSION'] = '1.4.0'
    environment.capture!
    expect(File.readlines(environment_file).grep(/RELEASE_FINISH_VERSION/).last).to eq("RELEASE_FINISH_VERSION=\n")
  end

  it 'resolves the selected version with tag_updates: :none, stages nothing, and stops at changed files', :aggregate_failures do
    allow(git).to receive_messages(check_unchanged!: nil, release_from: nil)
    ENV['INPUT_VERSION'] = '1.4.0'
    environment = described_class.new(branch_updates: :none, tag_updates: :none)
    environment.capture!
    environment.resolve!
    expect(File.read(environment_file)).to include("GEMSPEC_VERSION=1.2.3\n", "RELEASE_VERSION=1.4.0\n")
    expect(git).not_to have_received(:stage_changes!)
    expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(tag_updates: :none))
    allow(git).to receive(:check_unchanged!).and_raise(ArgumentError, 'changed')
    expect { environment.resolve! }.to raise_error(ArgumentError, 'changed')
  end

  it 'selects the version to finish only without the version input' do
    versions = [{}, { 'RELEASE_FINISH_VERSION' => '1.1.0' }, { 'INPUT_VERSION' => '1.4.0', 'RELEASE_FINISH_VERSION' => '1.1.0' }].map do |values|
      described_class.selected_version(RubyGemRelease::ExecutionProvider.new(environment: values))
    end
    expect(versions).to eq(['', '1.1.0', '1.4.0'])
  end

  it 'rejects unknown attestation kinds at capture, as the reusable workflow passes them', :aggregate_failures do
    ENV['INPUT_ATTESTATIONS'] = 'build-provenance'
    expect { described_class.new.capture! }.not_to raise_error
    ENV['INPUT_ATTESTATIONS'] = 'true'
    expect { described_class.new.capture! }.to raise_error(ArgumentError, 'unknown attestation kinds: true; use build-provenance, sbom')
  end

  it 'refuses the sbom kind at capture when the workflow has no SBOM, before exporting anything', :aggregate_failures do
    ENV['INPUT_ATTESTATIONS'] = 'build-provenance sbom'
    expect { described_class.new.capture! }
      .to raise_error(ArgumentError, 'attestations asks for sbom, but the release has no SBOM. Set sbom in rgr.json, or sbom: in the Rakefile.')
    expect(File.exist?(environment_file) ? File.read(environment_file) : '').to eq('')
    expect { described_class.new(sbom: :sbom).capture! }.not_to raise_error
  end

  it 'captures and resolves RubyGems prerelease versions and rejects SemVer prerelease syntax', :aggregate_failures do
    File.write('version.rb', "VERSION = '1.3.0.rc1'\n")
    ENV['INPUT_VERSION'] = '1.3.0.rc2'
    described_class.new.capture!
    File.write('version.rb', "VERSION = '1.3.0.rc2'\n")
    described_class.new.resolve!
    expect(File.read(environment_file)).to include("GEMSPEC_VERSION=1.3.0.rc1\n", "RELEASE_VERSION=1.3.0.rc2\n")
    ENV['INPUT_VERSION'] = '1.3.0-rc.2'
    expect { described_class.new.capture! }.to raise_error(ArgumentError, /RubyGems prerelease such as MAJOR.MINOR.PATCH.rc1/)
  end

  it 'exports independent private state files for successive captures' do
    described_class.new.capture!
    first = File.readlines(environment_file, chomp: true).grep(/\ARELEASE_STATE_FILE=/).last.delete_prefix('RELEASE_STATE_FILE=')
    RubyGemRelease::Workflow::State.new(path: first).record_next_version!('1.2.4')
    described_class.new.capture!
    second = File.readlines(environment_file, chomp: true).grep(/\ARELEASE_STATE_FILE=/).last.delete_prefix('RELEASE_STATE_FILE=')
    expect(first).not_to eq(second)
    expect(RubyGemRelease::Workflow::State.new(path: second).next_version).to be_nil
  end

  it 'exports the captured source commit timestamp rather than the workflow time' do
    ENV['SOURCE_DATE_EPOCH'] = ' '
    described_class.new.capture!
    expect(File.read(environment_file)).to include("SOURCE_DATE_EPOCH=1794054896\n")
    expect(git).to have_received(:timestamp).with('initial-commit')
  end

  it 'replaces a supplied timestamp with the source commit timestamp' do
    ENV['SOURCE_DATE_EPOCH'] = '1700000000'
    described_class.new.capture!
    expect(File.read(environment_file)).to include("SOURCE_DATE_EPOCH=1794054896\n")
  end

  it 'defaults the calendar date to UTC rather than the server timezone' do
    allow(Time).to receive(:now).and_return(Time.new(2026, 11, 7, 23, 30, 0, '-05:00'))
    described_class.new.capture!
    expect(File.read(environment_file)).to include("RELEASE_DATE=2026-11-08\n")
  end

  it 'retains the captured calendar date when a later phase crosses midnight' do
    ENV['TZ'] = 'America/New_York'
    allow(Time).to receive(:now).and_return(Time.utc(2026, 11, 8, 4, 30))
    described_class.new.capture!
    allow(Time).to receive(:now).and_return(Time.utc(2026, 11, 8, 5, 30))
    described_class.new.resolve!
    expect(File.readlines(environment_file).grep(/\ARELEASE_DATE=/)).to eq(["RELEASE_DATE=2026-11-07\n"])
  end

  it 'uses the configured timezone across midnight and daylight saving changes', :aggregate_failures do
    ENV['TZ'] = 'America/New_York'
    [[Time.utc(2026, 11, 8, 4, 30), '2026-11-07'], [Time.utc(2026, 7, 8, 4, 30), '2026-07-08']].each do |instant, date|
      File.write(environment_file, '')
      allow(Time).to receive(:now).and_return(instant)
      described_class.new.capture!
      expect(File.read(environment_file)).to include("RELEASE_DATE=#{date}\n")
    end
  end

  it 'rejects unknown timezones and traversal before configuring Git or exporting context', :aggregate_failures do
    ['Unknown/Zone', '../UTC', '', '-05:00'].each do |timezone|
      ENV['TZ'] = timezone
      expect { described_class.new.capture! }.to raise_error(ArgumentError, /timezone/)
    end
    expect(git).not_to have_received(:configure!)
    expect(File.read(environment_file)).to eq('')
  end

  it 'rejects a prepared version that does not honor the selected version', :aggregate_failures do
    ENV['INPUT_VERSION'] = '2.0.0'
    expect { described_class.new.resolve! }.to raise_error(/does not match selected version/)
    expect(File.read(environment_file)).to eq('')
  end

  it 'enforces the persisted semantic selection even when no explicit version was supplied' do
    ENV['SOURCE_COMMIT'] = 'a' * 40
    decision = RubyGemRelease::SemanticRelease::Decision.new(head: 'a' * 40, last_release: nil, commits: [],
                                                             release_type: 'minor', version: '2.0.0', notes: 'Generated.')
    expect { described_class.new.resolve!(analysis: decision) }.to raise_error(ArgumentError, /differs/)
    expect(git).not_to have_received(:stage_changes!)
    File.write('version.rb', "VERSION = '2.0.0'\n")
    described_class.new.resolve!(analysis: decision)
    expect(File.read(environment_file)).to include("RELEASE_VERSION=2.0.0\n")
  end

  it 'rejects a missing specification before recording a release', :aggregate_failures do
    ENV['GEMSPEC_PATH'] = 'missing.gemspec'
    expect { described_class.new.resolve! }.to raise_error(ArgumentError, /existing file/)
    expect(File.read(environment_file)).to eq('')
  end

  it 'rejects non-default-branch publication before configuring Git' do
    ENV['GITHUB_REF'] = 'refs/heads/topic'
    expect { described_class.new.capture! }.to raise_error(/default branch/)
  end

  it 'captures from an explicitly allowed branch and checks that branch on the remote', :aggregate_failures do
    ENV['GITHUB_REF'] = 'refs/heads/1-2-stable'
    described_class.new(branches: %w[master 1-2-stable]).capture!
    expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(branch: '1-2-stable', directory: directory))
    expect(File.read(environment_file)).to include("GEMSPEC_VERSION=1.2.3\n")
    ENV['GITHUB_REF'] = 'refs/heads/master'
    described_class.new(branches: %w[master 1-2-stable]).capture!
    expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(branch: nil, directory: directory))
  end

  it 'rejects branches that are not listed, including the default branch', :aggregate_failures do
    expect { described_class.new(branches: ['1-2-stable']).capture! }.to raise_error(/explicitly allowed branch/)
    ENV['GITHUB_REF'] = 'refs/heads/topic'
    expect { described_class.new(branches: %w[master 1-2-stable]).capture! }.to raise_error(/explicitly allowed branch/)
    expect(git).not_to have_received(:configure!)
  end

  context 'when a channel build follows a workflow run' do
    let(:event_file) { File.join(directory, 'event.json') }
    let(:build) { described_class.new(branches: %w[master 1-2-stable], channels: %w[next]) }

    before do
      File.write(event_file, JSON.generate('workflow_run' => { 'head_branch' => '1-2-stable' }))
      ENV.update('GITHUB_EVENT_NAME' => 'workflow_run', 'GITHUB_EVENT_PATH' => event_file, 'INPUT_VERSION' => 'next')
      allow(git).to receive_messages(tag_commit: nil, tag_commits: {}, tags_from: [], tags_with: [], highest_stable_release: nil, released_from: 'released-source')
    end

    it 'releases from the branch CI ran on, not the default branch of GITHUB_REF', :aggregate_failures do
      build.capture!
      expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(branch: '1-2-stable', directory: directory))
    end

    it 'releases an exact build version from the branch CI ran on too' do
      ENV['INPUT_VERSION'] = '1.2.3.pre.next.1'
      build.capture!
      expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(branch: '1-2-stable', directory: directory))
    end

    it 'refuses a branch CI ran on that is not listed' do
      File.write(event_file, JSON.generate('workflow_run' => { 'head_branch' => 'topic' }))
      expect { build.capture! }.to raise_error(/explicitly allowed branch/)
    end

    it 'refuses a release that is no channel build, before it touches the checkout', :aggregate_failures do
      { '' => 'the version is empty', '1.2.4' => 'version 1.2.4 is not one', '1.2.4.rc1' => 'version 1.2.4.rc1 is not one',
        '1.2.3.pre.beta.1' => 'version 1.2.3.pre.beta.1 is not one' }.each do |version, reason|
        ENV['INPUT_VERSION'] = version
        expect { build.capture! }.to raise_error(ArgumentError, "Only a build of a declared prerelease channel can start from workflow_run, and #{reason}. " \
                                                                'For a channel build, pass the channel or the exact version of the build. Start any other release with workflow_dispatch.')
      end
      expect(RubyGemRelease::SourceControl::Git).not_to have_received(:new)
      expect(File.read(environment_file)).to be_empty
    end

    it 'refuses every release of a workflow without channels', :aggregate_failures do
      ['', '1.2.4', '1.2.3.pre.next.1'].each do |version|
        ENV['INPUT_VERSION'] = version
        expect { described_class.new(semantic: true).capture! }.to raise_error(ArgumentError, /Start any other release with workflow_dispatch/)
      end
    end

    it 'accepts a release that another event starts', :aggregate_failures do
      ENV['INPUT_VERSION'] = ''
      %w[push schedule workflow_dispatch].each do |event|
        ENV['GITHUB_EVENT_NAME'] = event
        expect { build.capture! }.not_to raise_error
      end
    end
  end

  it 'rejects dirty dependencies before evaluating the gemspec or exporting context', :aggregate_failures do
    File.write('fixture.gemspec', "raise 'gemspec must not load'\n")
    allow(git).to receive(:check_clean!).and_raise('Release requires a clean checkout')
    expect { described_class.new.capture! }.to raise_error(/clean checkout/)
    expect(git).not_to have_received(:check_current!)
    expect(File.read(environment_file)).to eq('')
  end

  it 'leaves existing tags and publication checks to the publishing tasks' do
    File.write('version.rb', "VERSION = '2.0.0'\n")
    described_class.new.resolve!
    expect(Net::HTTP).not_to have_received(:start)
    expect(git).to have_received(:stage_changes!)
    expect(File.read(environment_file)).to include("RELEASE_VERSION=2.0.0\n")
  end

  it 'uses the supplied destination authentication policy without contacting RubyGems' do
    destination = instance_double(RubyGemRelease::Publisher, authentication: nil)
    described_class.new.resolve!(publisher: destination)
    expect(Net::HTTP).not_to have_received(:start)
    expect(File.read(environment_file)).to include("RELEASE_VERSION=1.2.3\n", "RELEASE_AUTH_MODE=\n")
  end

  it 'rejects unsupported automatic authentication before version checks or staging' do
    destination = instance_double(RubyGemRelease::Publisher, authentication: 'unsupported')
    expect { described_class.new.resolve!(publisher: destination) }.to raise_error(ArgumentError, /unsupported publisher authentication/)
    expect(git).not_to have_received(:stage_changes!)
    expect(File.read(environment_file)).to eq('')
  end

  context 'with a provider-neutral environment' do
    let(:values) { { 'SOURCE_REF' => 'refs/heads/master', 'DEFAULT_BRANCH' => 'master', 'RELEASE_DATA_DIR' => directory } }
    let(:provider) { RubyGemRelease::ExecutionProvider.new(environment: values) }

    it 'captures the explicitly configured package instead of rediscovering root specifications' do
      File.write('other.gemspec', "raise 'unselected gemspec must not load'\n")
      package = RubyGemRelease::Package::RubyGem.new(gemspec: 'fixture.gemspec', directory: directory)
      described_class.new(provider: provider).capture!(package: package)
      expect(values).to include('GEMSPEC_PATH' => package.gemspec, 'GEMSPEC_VERSION' => '1.2.3')
      expect(git).to have_received(:check_clean!)
      expect(git).to have_received(:check_current!).with(allow_ancestor: true)
    end

    it 'captures custom package metadata without requiring a gemspec accessor' do
      package = Struct.new(:version).new('2.3.4')
      values['GEMSPEC_PATH'] = 'stale.gemspec'
      described_class.new(provider: provider).capture!(package: package)
      expect(values).to include('GEMSPEC_PATH' => '', 'GEMSPEC_VERSION' => '2.3.4')
    end

    it 'captures and resolves without using Actions files or RubyGems' do
      File.write('other.gemspec', "raise 'unselected gemspec must not load'\n")
      values['INPUT_GEMSPEC_PATH'] = 'fixture.gemspec'
      destination = instance_double(RubyGemRelease::Publisher, authentication: nil)
      instance = described_class.new(provider: provider)
      instance.capture!
      File.write('version.rb', "VERSION = '2.0.0'\n")
      instance.resolve!(publisher: destination)
      expect(values).to include('GEMSPEC_VERSION' => '1.2.3', 'RELEASE_VERSION' => '2.0.0', 'RELEASE_DATA_DIR' => directory)
      expect(File).to exist(values.fetch('RELEASE_STATE_FILE'))
      expect(git).to have_received(:configure!).with(name: 'ruby-gem-release', email: 'ruby-gem-release@localhost')
      expect(Net::HTTP).not_to have_received(:start)
      expect(File.read(environment_file)).to eq('')
    end

    it 'checks the provider ref rather than an unrelated GitHub ref' do
      values['SOURCE_REF'] = 'refs/heads/topic'
      expect { described_class.new(provider: provider).capture! }.to raise_error(/default branch/)
      expect(git).not_to have_received(:configure!)
    end
  end

  context 'with a prerelease channel' do
    def capture(channels = %w[next], **)
      described_class.new(channels: channels, **).capture!
      File.readlines(environment_file, chomp: true).grep(/\ARELEASE_CHANNEL_VERSION=/).last.delete_prefix('RELEASE_CHANNEL_VERSION=')
    end

    def tags(commits)
      allow(git).to receive(:tag_commits).with('v1.2.3-next.*').and_return(commits)
    end

    def stable_release(version)
      RubyGemRelease::SourceControl::ReleaseHistory::Release.new(version: version, commit: 'release-commit', source: 'released-source', placed: 'release-commit', updates: '')
    end

    before do
      ENV['INPUT_VERSION'] = 'next'
      allow(git).to receive_messages(tag_commit: nil, contains?: false, tags_from: [], tags_with: [], highest_stable_release: nil, released_from: 'released-source')
    end

    it 'starts at 1 without tags of the channel for the version', :aggregate_failures do
      tags({})
      expect(capture).to eq('1.2.3.pre.next.1')
      expect(File.read(environment_file)).to include("GEMSPEC_VERSION=1.2.3\n")
    end

    it 'takes one more than the highest number, across gaps, ignoring other channels, prereleases, and stable tags' do
      tags('v1.2.3-next.1' => 'a', 'v1.2.3-next.9' => 'b', 'v1.2.3-next.10' => 'c', 'v1.2.3-next.x' => 'd', 'v1.2.3-next.1.1' => 'e', 'v1.2.3-next.010' => 'f')
      expect(capture).to eq('1.2.3.pre.next.11')
    end

    it 'finishes the highest build of the source commit, whatever was released since', :aggregate_failures do
      allow(git).to receive(:tag_commit).with('1.2.3').and_return('released-commit')
      allow(git).to receive(:tags_from).with('initial-commit', 'v*-next.*').and_return(%w[v1.2.2-next.12 v1.2.3-next.9 v1.2.3-next.10 v1.2.4-other-next.1])
      %i[push pull_request none].each { |setting| expect(capture(branch_updates: setting)).to eq('1.2.3.pre.next.10') }
      File.write('version.rb', "VERSION = '1.3.0.rc1'\n")
      expect(capture).to eq('1.2.3.pre.next.10')
    end

    it 'refuses a new number for a source commit that a build already includes', :aggregate_failures do
      tags('v1.2.3-next.1' => 'release')
      allow(git).to receive(:tags_with).with('initial-commit', 'v*-next.*').and_return(%w[v1.2.2-other-next.1 v1.2.2-next.4])
      allow(git).to receive(:released_from).with('v1.2.2-next.4').and_return('newer-commit')
      expect { capture }.to raise_error(ArgumentError, 'v1.2.2-next.4 already includes source commit initial-commit; start a new run from a newer commit')
    end

    it 'refuses a new number for a source commit without the source of the highest stable release, with every setting', :aggregate_failures do
      tags({})
      allow(git).to receive_messages(highest_stable_release: stable_release('1.2.2'))
      message = 'source commit initial-commit does not include released-source, which v1.2.2 was released from; start a new run from a newer commit'
      %i[push pull_request none].each { |setting| expect { capture(branch_updates: setting) }.to raise_error(ArgumentError, message) }
      allow(git).to receive(:contains?).with('initial-commit', 'released-source').and_return(true)
      %i[push pull_request none].each { |setting| expect(capture(branch_updates: setting)).to eq('1.2.3.pre.next.1') }
    end

    context 'without branch updates' do
      def capture_after(released, file: '1.2.3')
        File.write('version.rb', "VERSION = '#{file}'\n")
        allow(git).to receive_messages(highest_stable_release: (stable_release(released) if released), contains?: true, tag_commits: {})
        capture(branch_updates: :none)
      end

      it 'uses the version file while it is higher than the last release, and the next patch after that', :aggregate_failures do
        expect(capture_after(nil, file: '0.0.0')).to eq('0.0.0.pre.next.1')
        expect(capture_after('1.2.2')).to eq('1.2.3.pre.next.1')
        expect(capture_after('1.2.3')).to eq('1.2.4.pre.next.1')
        expect(capture_after('1.10.9', file: '1.9.0')).to eq('1.10.10.pre.next.1')
        expect(capture_after('1.2.3', file: '1.2.3.rc1')).to eq('1.2.4.pre.next.1')
        expect { capture_after('1.2.3', file: '1.3.0.rc1') }.to raise_error(ArgumentError, /the version is the prerelease 1.3.0.rc1/)
      end

      it 'stops when another branch released the version' do
        allow(git).to receive(:tag_commit).with('1.2.4').and_return('other-branch')
        expect { capture_after('1.2.3') }.to raise_error(ArgumentError, 'version 1.2.4 is already released as v1.2.4; a channel builds the next version, so raise the version in the version file, because another branch released this one')
      end
    end

    context 'with an exact build version' do
      def capture_exact(version, ...)
        ENV['INPUT_VERSION'] = version
        capture(...)
      end

      it 'takes the next build of the channel, or the build that the commit has', :aggregate_failures do
        tags('v1.2.3-next.1' => 'a')
        expect(capture_exact('1.2.3.pre.next.2')).to eq('1.2.3.pre.next.2')
        expect(RubyGemRelease::Version::Channel.current).to eq('next')
        allow(git).to receive(:tags_from).with('initial-commit', 'v*-next.*').and_return(%w[v1.2.2-next.4])
        expect(capture_exact('1.2.2.pre.next.4')).to eq('1.2.2.pre.next.4')
      end

      it 'knows the channel before it reads the tags' do
        allow(git).to receive(:tag_commits) { { "v1.2.3-#{RubyGemRelease::Version::Channel.current}.4" => 'a' } }
        expect(capture_exact('1.2.3.pre.next.5')).to eq('1.2.3.pre.next.5')
      end

      it 'refuses any other build of the channel', :aggregate_failures do
        tags('v1.2.3-next.1' => 'a')
        %w[1.2.3.pre.next.1 1.2.3.pre.next.3 1.3.0.pre.next.2].each do |version|
          expect { capture_exact(version) }
            .to raise_error(ArgumentError, "version #{version} is not the next build of the next channel, 1.2.3.pre.next.2; use that version, or next")
        end
      end

      it 'leaves a prerelease of no declared channel an ordinary one', :aggregate_failures do
        tags({})
        %w[1.2.3.rc1 1.2.3.pre.beta.1].each { |version| expect(capture_exact(version)).to eq('') }
        expect(capture_exact('1.2.3.pre.next.7', nil)).to eq('')
        expect(RubyGemRelease::Version::Channel.current).to be_nil
      end
    end

    it 'exports no channel version for a version or an empty version input', :aggregate_failures do
      ['', '1.2.4'].each do |version|
        ENV['INPUT_VERSION'] = version
        expect(capture).to eq('')
      end
    end

    it 'needs a declared channel, a supporting workflow, a stable version, and an unreleased version', :aggregate_failures do
      tags({})
      expect { capture([]) }.to raise_error(ArgumentError, /version next names no declared prerelease channel; declared channels: none/)
      expect { capture(%w[beta]) }.to raise_error(ArgumentError, 'version next names no declared prerelease channel; declared channels: beta')
      expect { capture(nil, unsupported: 'Workflow::SemanticRubyGem') }.to raise_error(ArgumentError, 'Workflow::SemanticRubyGem does not support prerelease channels, such as version next')
      allow(git).to receive(:tag_commit).with('1.2.3').and_return('released-commit')
      expect { capture }.to raise_error(ArgumentError, /version 1.2.3 is already released as v1.2.3; a channel builds the next version/)
      File.write('version.rb', "VERSION = '1.3.0.rc1'\n")
      expect { capture }.to raise_error(ArgumentError, /build on the next stable version, but the version is the prerelease 1.3.0.rc1; set a stable version such as 1.3.0/)
      expect(File.read(environment_file)).to eq('')
    end

    it 'resolves the prepared channel version and rejects a different one', :aggregate_failures do
      tags({})
      capture
      File.write('version.rb', "VERSION = '1.2.3.pre.next.1'\n")
      described_class.new.resolve!
      expect(File.read(environment_file)).to include("RELEASE_VERSION=1.2.3.pre.next.1\n")
      File.write('version.rb', "VERSION = '1.2.3'\n")
      expect { described_class.new.resolve! }.to raise_error(/Prepared version 1.2.3 does not match selected version 1.2.3.pre.next.1/)
    end
  end

  context 'when configuring composite action inputs' do
    before do
      ENV.update('INPUT_GEMSPEC_PATH' => 'fixture.gemspec', 'DEFAULT_BRANCH' => 'master',
                 'GIT_USER_NAME' => 'Fixture', 'GIT_USER_EMAIL' => 'fixture@example.com', 'RUBYGEMS_OWNER_ID' => '123')
    end

    it 'exports inputs for later action steps' do
      described_class.new.configure!
      expect(File.read(environment_file)).to include("INPUT_GEMSPEC_PATH=fixture.gemspec\n", "RUBYGEMS_OWNER_ID=123\n", "TZ=UTC\n")
    end

    it 'exports the configured timezone for subsequent steps' do
      ENV['TZ'] = 'America/New_York'
      described_class.new.configure!
      expect(File.read(environment_file)).to include("TZ=America/New_York\n")
    end

    it 'rejects an invalid timezone before exporting inputs', :aggregate_failures do
      ENV['TZ'] = 'Unknown/Zone'
      expect { described_class.new.configure! }.to raise_error(ArgumentError, /timezone/)
      expect(File.read(environment_file)).to eq('')
    end

    it 'exports the attestation kinds on one line, so that publication knows what was asked for' do
      ENV['INPUT_ATTESTATIONS'] = "build-provenance,\n build-provenance\n"
      described_class.new.configure!
      expect(File.read(environment_file)).to include("INPUT_ATTESTATIONS=build-provenance\n")
    end

    it 'accepts known attestation kinds, separated by spaces or commas, and rejects others before exporting inputs', :aggregate_failures do
      ['', 'build-provenance', 'sbom', ' build-provenance, sbom build-provenance '].each do |value|
        ENV['INPUT_ATTESTATIONS'] = value
        expect { described_class.new.configure! }.not_to raise_error
      end
      File.write(environment_file, '')
      %w[true build-provenance,sboms].each do |value|
        ENV['INPUT_ATTESTATIONS'] = value
        expect { described_class.new.configure! }.to raise_error(ArgumentError, /unknown attestation kinds: (true|sboms); use build-provenance, sbom/)
      end
      expect(File.read(environment_file)).to eq('')
    end

    it 'checks a channel named by the version input before exporting inputs', :aggregate_failures do
      ENV['INPUT_VERSION'] = 'next'
      described_class.new.configure!
      expect(File.read(environment_file)).to include("INPUT_VERSION=next\n")
      File.write(environment_file, '')
      ENV['INPUT_VERSION'] = 'Next'
      expect { described_class.new.configure! }.to raise_error(ArgumentError, /invalid prerelease channel "Next"/)
      expect(File.read(environment_file)).to eq('')
    end

    it 'rejects environment-file injection before exporting any inputs', :aggregate_failures do
      ENV['GIT_USER_EMAIL'] = "fixture@example.com\nINJECTED=value"
      expect { described_class.new.configure! }.to raise_error(ArgumentError, /line breaks/)
      expect(File.read(environment_file)).to eq('')
    end
  end
end
