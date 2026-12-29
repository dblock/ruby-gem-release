# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/release_host/github'
require 'ruby-gem-release/assets'
require 'ruby-gem-release/package/ruby_gem'
require 'tmpdir'

RSpec.describe RubyGemRelease::ReleaseHost::GitHub do
  let(:publisher) { described_class.new(repository: 'example/gem') }
  let(:release) { RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: Date.new(2026, 11, 7)) }
  let(:status) { instance_double(Process::Status, success?: true) }
  let(:directory) { Dir.mktmpdir }

  def artifact
    File.join(directory, 'gem with spaces.gem')
  end

  before do
    File.write(artifact, 'gem')
    allow(Open3).to receive(:capture3).and_return(["https://github.com/example/gem/releases/tag/v1.2.3\n", '', status])
    allow(Open3).to receive(:capture3).with('gh', 'api', '--include', anything).and_return(["HTTP/2.0 404 Not Found\n\n{}", '', status])
  end

  after { FileUtils.remove_entry(directory) }

  it 'creates a release with a verified tag and the supplied artifact', :aggregate_failures do
    expect(publisher.publish!(release, artifacts: [artifact])).to eq('https://github.com/example/gem/releases/tag/v1.2.3')
    expect(Open3).to have_received(:capture3).with(
      'gh', 'release', 'create', 'v1.2.3', '--repo', 'example/gem', '--verify-tag', '--title', 'v1.2.3', '--generate-notes', artifact
    )
  end

  it 'propagates failed creation without retrying or overwriting' do
    allow(Open3).to receive(:capture3).and_return(['', 'release already exists', instance_double(Process::Status, success?: false)])
    allow(Open3).to receive(:capture3).with('gh', 'api', '--include', anything).and_return(["HTTP/2.0 404 Not Found\n\n{}", '', status])
    expect { publisher.publish!(release) }.to raise_error(RuntimeError, /release already exists/)
  end

  context 'when GitHub does not see the pushed tag yet' do
    let(:unseen) do
      ['', "tag v1.2.3 doesn't exist in the repo example/gem, aborting due to --verify-tag flag\n", instance_double(Process::Status, success?: false)]
    end

    before { allow(Kernel).to receive(:sleep) }

    it 'creates the release again after a delay', :aggregate_failures do
      allow(Open3).to receive(:capture3).with('gh', 'release', 'create', any_args).and_return(unseen, unseen, ["https://github.com/example/gem/releases/tag/v1.2.3\n", '', status])
      expect(publisher.publish!(release)).to eq('https://github.com/example/gem/releases/tag/v1.2.3')
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', any_args).exactly(3).times
      expect(Kernel).to have_received(:sleep).with(5).twice
    end

    it 'fails after six attempts', :aggregate_failures do
      allow(Open3).to receive(:capture3).with('gh', 'release', 'create', any_args).and_return(unseen)
      expect { publisher.publish!(release) }.to raise_error(RuntimeError, /GitHub Release creation failed: tag v1.2.3 doesn't exist/)
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', any_args).exactly(6).times
    end
  end

  it 'sets an explicit latest policy on creation rather than correcting it afterward' do
    [true, false].each do |latest|
      described_class.new(repository: 'example/gem', latest: latest).publish!(release)
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', 'v1.2.3', '--repo', 'example/gem', '--verify-tag', '--title', 'v1.2.3', "--latest=#{latest}", '--generate-notes')
    end
    expect { described_class.new(latest: 'false') }.to raise_error(ArgumentError, /latest/)
  end

  it 'uses the persisted notes verbatim instead of requesting platform-generated notes and cleans up the private file' do
    semantic = RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.4', date: release.date, notes: "### Features\n\n- Add endpoint.")
    path = nil
    allow(Open3).to receive(:capture3).with('gh', 'release', 'create', any_args) do |*arguments|
      expect(arguments).not_to include('--generate-notes')
      path = arguments[arguments.index('--notes-file') + 1]
      expect(File.read(path)).to eq(semantic.notes)
      expect(File.stat(path).mode & 0o777).to eq(0o600)
      ['', '', status]
    end
    publisher.publish!(semantic)
    expect(File).not_to exist(path)
  end

  it 'rejects empty custom notes before creating a hosted release' do
    semantic = RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: release.date, notes: ' ')
    expect { publisher.publish!(semantic) }.to raise_error(ArgumentError, /must not be empty/)
    expect(Open3).not_to have_received(:capture3)
  end

  it 'rejects missing artifacts before invoking gh', :aggregate_failures do
    expect { publisher.publish!(release, artifacts: [File.join(directory, 'missing.gem')]) }.to raise_error(ArgumentError, /existing file/)
    expect(Open3).not_to have_received(:capture3)
  end

  it 'rejects artifact paths with GitHub label syntax', :aggregate_failures do
    path = File.join(directory, 'gem#label.gem')
    File.write(path, 'gem')
    expect { publisher.publish!(release, artifacts: [path]) }.to raise_error(ArgumentError, /without #/)
    expect(Open3).not_to have_received(:capture3)
  end

  it 'rejects invalid repository identifiers' do
    expect { described_class.new(repository: '--repo') }.to raise_error(ArgumentError, %r{OWNER/REPO})
  end

  it 'uses gh checkout inference when no repository is configured' do
    original = ENV.delete('GITHUB_REPOSITORY')
    described_class.new.publish!(release)
    expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', 'v1.2.3', '--verify-tag', '--title', 'v1.2.3', '--generate-notes')
  ensure
    ENV['GITHUB_REPOSITORY'] = original if original
  end

  it 'attaches the package-owned exact artifact' do
    package = instance_double(RubyGemRelease::Package::RubyGem, artifacts: [artifact])
    publisher.publish!(release, package: package)
    expect(package).to have_received(:artifacts).with(release)
  end

  it 'attaches every collection artifact to the same hosted release' do
    require 'ruby-gem-release/package/collection'
    second = File.join(directory, 'example-1.2.3-java.gem')
    File.write(second, 'java gem')
    package = instance_double(RubyGemRelease::Package::Collection, artifacts: [artifact, second])
    publisher.publish!(release, package: package)
    expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', 'v1.2.3', '--repo', 'example/gem', '--verify-tag', '--title', 'v1.2.3', '--generate-notes', artifact, second)
  end

  it 'attaches release assets and their inventory next to the package archives' do
    asset = File.join(directory, 'tool.tar.gz')
    File.write(asset, 'tool')
    assets = instance_double(RubyGemRelease::Assets, artifacts: [asset])
    publisher.publish!(release, package: instance_double(RubyGemRelease::Package::RubyGem, artifact: artifact), assets: assets)
    expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', 'v1.2.3', '--repo', 'example/gem', '--verify-tag', '--title', 'v1.2.3', '--generate-notes', artifact, asset)
  end

  it 'rejects release assets named like a package archive before invoking gh', :aggregate_failures do
    other = Dir.mktmpdir
    asset = File.join(other, File.basename(artifact))
    File.write(asset, 'not the gem')
    assets = instance_double(RubyGemRelease::Assets, artifacts: [asset])
    expect { publisher.publish!(release, package: instance_double(RubyGemRelease::Package::RubyGem, artifact: artifact), assets: assets) }
      .to raise_error(/collide with package file names/)
    expect(Open3).not_to have_received(:capture3)
  ensure
    FileUtils.remove_entry(other)
  end

  it 'rejects invalid versions, including SemVer prerelease syntax, before invoking gh', :aggregate_failures do
    %w[1.2.03 1.2.3-rc.1].each do |version|
      expect { publisher.publish!(release.with_version(version)) }.to raise_error(ArgumentError, /MAJOR.MINOR.PATCH/)
    end
    expect(Open3).not_to have_received(:capture3)
  end

  { nil => [], 'v1.2.2' => [], 'nightly' => [], 'v1.10.0' => ['--latest=false'] }.each do |current, options|
    it "#{options.empty? ? 'may take' : 'does not take'} the latest release from #{current || 'nothing'} with latest: :highest" do
      if current
        allow(Open3).to receive(:capture3).with('gh', 'api', '--include', 'repos/example/gem/releases/latest')
                                          .and_return(["HTTP/2.0 200 OK\n\n#{JSON.generate(tag_name: current)}", '', status])
      end
      described_class.new(repository: 'example/gem', latest: :highest).publish!(release)
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', 'v1.2.3', '--repo', 'example/gem', '--verify-tag', '--title', 'v1.2.3', *options, '--generate-notes')
    end
  end

  it 'marks a prerelease as one and never as the latest release, whatever the latest policy' do
    prerelease = release.with_version('1.3.0.rc1')
    [nil, true, false].each { |latest| described_class.new(repository: 'example/gem', latest: latest).publish!(prerelease) }
    expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', 'v1.3.0.rc1', '--repo', 'example/gem', '--verify-tag', '--title', 'v1.3.0.rc1',
                                                   '--prerelease', '--latest=false', '--generate-notes').exactly(3).times
  end

  it 'names a channel prerelease by its SemVer tag and never makes it the latest release', :aggregate_failures do
    ENV['INPUT_VERSION'] = 'next'
    described_class.new(repository: 'example/gem', latest: true).publish!(release.with_version('1.3.0.pre.next.2'))
    expect(Open3).to have_received(:capture3).with('gh', 'api', '--include', 'repos/example/gem/releases/tags/v1.3.0-next.2')
    expect(Open3).to have_received(:capture3).with('gh', 'release', 'create', 'v1.3.0-next.2', '--repo', 'example/gem', '--verify-tag', '--title', 'v1.3.0-next.2',
                                                   '--prerelease', '--latest=false', '--generate-notes')
  ensure
    ENV.delete('INPUT_VERSION')
  end

  context 'when removing old channel prereleases' do
    def releases
      [{ 'id' => 1, 'tag_name' => 'v0.2.0-next.9', 'prerelease' => true }, { 'id' => 2, 'tag_name' => 'v0.2.0-next.10', 'prerelease' => true },
       { 'id' => 3, 'tag_name' => 'v0.3.0-next.1', 'prerelease' => true }, { 'id' => 4, 'tag_name' => 'v0.2.0-next.2', 'prerelease' => true },
       { 'id' => 10, 'tag_name' => 'v0.3.0-next.2', 'prerelease' => true }, { 'id' => 11, 'tag_name' => 'v0.3.0-next.3', 'prerelease' => true },
       { 'id' => 5, 'tag_name' => 'v0.1.0', 'prerelease' => false }, { 'id' => 6, 'tag_name' => 'v0.2.0-beta.1', 'prerelease' => true },
       { 'id' => 7, 'tag_name' => 'v0.2.0-next.1', 'prerelease' => false }, { 'id' => 8, 'tag_name' => 'v0.2.0-next-gen.1', 'prerelease' => true },
       { 'id' => 9, 'tag_name' => 'v0.2.0.rc1', 'prerelease' => true }]
    end
    let(:api) { instance_double(RubyGemRelease::GitHubAPI, list: releases, get: releases.map { |item| { 'ref' => "refs/tags/#{item['tag_name']}" } }) }

    def deleted
      @deleted ||= []
    end

    before do
      allow(api).to receive(:delete) do |path|
        deleted << path
        :deleted
      end
    end

    it 'removes releases and then tags beyond the newest kept, keeping the highest build of each version and the current one', :aggregate_failures do
      expect(publisher.prune_prereleases!(channel: 'next', keep: 2, current: 'v0.3.0-next.3', api: api)).to eq(%w[v0.3.0-next.1 v0.2.0-next.9 v0.2.0-next.2])
      expect(api).to have_received(:list).with('releases')
      expect(api).to have_received(:get).with('git/matching-refs/tags/v')
      expect(deleted).to eq(%w[releases/3 git/refs/tags/v0.3.0-next.1 releases/1 git/refs/tags/v0.2.0-next.9 releases/4 git/refs/tags/v0.2.0-next.2])
      deleted.clear
      expect(publisher.prune_prereleases!(channel: 'next', keep: 1, current: 'v0.3.0-next.2', api: api)).to eq(%w[v0.3.0-next.1 v0.2.0-next.9 v0.2.0-next.2])
      expect(publisher.prune_prereleases!(channel: 'next', keep: 6, current: 'v0.3.0-next.3', api: api)).to eq([])
    end

    it 'leaves draft prereleases and their tags', :aggregate_failures do
      drafted = releases.map { |item| item['id'] == 4 ? item.merge('draft' => true) : item }
      allow(api).to receive(:list).and_return(drafted)
      expect(publisher.prune_prereleases!(channel: 'next', keep: 2, current: 'v0.3.0-next.3', api: api)).to eq(%w[v0.3.0-next.1 v0.2.0-next.9])
      expect(deleted).not_to include('releases/4', 'git/refs/tags/v0.2.0-next.2')
    end

    it 'removes the highest build of a version once that version is released, but never the release itself', :aggregate_failures do
      allow(api).to receive(:list).and_return(releases + [{ 'id' => 12, 'tag_name' => 'v0.2.0', 'prerelease' => false }])
      expect(publisher.prune_prereleases!(channel: 'next', keep: 2, current: 'v0.3.0-next.3', api: api)).to eq(%w[v0.3.0-next.1 v0.2.0-next.10 v0.2.0-next.9 v0.2.0-next.2])
      expect(deleted).not_to include('releases/12', 'git/refs/tags/v0.2.0')
    end

    it 'reports only builds it removed, and on a rerun removes a channel tag left without its release', :aggregate_failures do
      allow(api).to receive(:delete).with('git/refs/tags/v0.3.0-next.1').and_raise(RuntimeError, 'GitHub API request failed (HTTP 422)')
      expect { publisher.prune_prereleases!(channel: 'next', keep: 2, current: 'v0.3.0-next.3', api: api) }.to raise_error(/HTTP 422/)
      expect(deleted).to eq(%w[releases/3])
      allow(api).to receive_messages(list: releases.reject { |item| item['id'] == 3 }, get: [{ 'ref' => 'refs/tags/v0.3.0-next.1' }, { 'ref' => 'refs/tags/v0.3.0-next.3' }, { 'ref' => 'refs/tags/v0.2.0-beta.1' }])
      allow(api).to receive(:delete).and_return(:missing)
      allow(api).to receive(:delete).with('git/refs/tags/v0.3.0-next.1').and_return(:deleted)
      expect(publisher.prune_prereleases!(channel: 'next', keep: 2, current: 'v0.3.0-next.3', api: api)).to eq(%w[v0.3.0-next.1])
      expect(api).not_to have_received(:delete).with('git/refs/tags/v0.2.0-beta.1')
      allow(api).to receive_messages(get: [{ 'ref' => 'refs/tags/v0.3.0-next.4' }])
      expect(publisher.prune_prereleases!(channel: 'next', keep: 2, current: 'v0.3.0-next.3', api: api)).to eq([])
      expect(api).not_to have_received(:delete).with('git/refs/tags/v0.3.0-next.4')
      allow(api).to receive_messages(get: nil)
      expect(publisher.prune_prereleases!(channel: 'next', keep: 2, current: 'v0.3.0-next.3', api: api)).to eq([])
    end
  end

  context 'with an existing release' do
    let(:metadata) do
      {
        tag_name: 'v1.2.3', name: 'v1.2.3', draft: false, prerelease: false,
        html_url: 'https://github.com/example/gem/releases/tag/v1.2.3',
        assets: [{ name: File.basename(artifact), digest: "sha256:#{Digest::SHA256.file(artifact).hexdigest}" }]
      }
    end

    before do
      allow(Open3).to receive(:capture3).with('gh', 'api', '--include', anything) do
        ["HTTP/2.0 200 OK\r\n\r\n#{JSON.generate(metadata)}", '', status]
      end
    end

    it 'verifies matching assets without creating or uploading again' do
      publisher.publish!(release, artifacts: [artifact])
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
    end

    it 'reconciles latest status once and accepts a lost successful edit response on repetition' do
      latest = { tag_name: 'v1.2.3' }
      allow(Open3).to receive(:capture3).with('gh', 'api', '--include', 'repos/example/gem/releases/latest') do
        ["HTTP/2.0 200 OK\n\n#{JSON.generate(latest)}", '', status]
      end
      allow(Open3).to receive(:capture3).with('gh', 'release', 'edit', any_args) do |*arguments|
        expect(arguments).to include('--latest=false')
        latest[:tag_name] = 'v2.0.0'
        ['', 'Response lost', instance_double(Process::Status, success?: false)]
      end
      configured = described_class.new(repository: 'example/gem', latest: false)
      expect { configured.publish!(release, artifacts: [artifact]) }.to raise_error(/Response lost/)
      expect { configured.publish!(release, artifacts: [artifact]) }.not_to raise_error
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'edit', any_args).once
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', 'create', any_args)
    end

    it 'accepts an existing prerelease and corrects one that is not marked as a prerelease', :aggregate_failures do
      prerelease = release.with_version('1.3.0.rc1')
      metadata.merge!(tag_name: 'v1.3.0.rc1', name: 'v1.3.0.rc1', prerelease: true)
      allow(Open3).to receive(:capture3).with('gh', 'api', '--include', 'repos/example/gem/releases/latest') do
        ["HTTP/2.0 200 OK\n\n#{JSON.generate(tag_name: 'v1.2.3')}", '', status]
      end
      publisher.publish!(prerelease, artifacts: [artifact])
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
      metadata[:prerelease] = false
      publisher.publish!(prerelease, artifacts: [artifact])
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'edit', 'v1.3.0.rc1', '--title', 'v1.3.0.rc1', '--draft=false', '--prerelease=true', '--latest=false',
                                                     '--repo', 'example/gem')
    end

    context 'with release assets' do
      def assets
        instance_double(RubyGemRelease::Assets, artifacts: [asset])
      end

      def asset
        File.join(directory, 'tool.tar.gz')
      end

      before { File.write(asset, 'tool') }

      it 'uploads missing release assets without replacement' do
        publisher.publish!(release, artifacts: [artifact], assets: assets)
        expect(Open3).to have_received(:capture3).with('gh', 'release', 'upload', 'v1.2.3', '--repo', 'example/gem', asset)
        expect(Open3).not_to have_received(:capture3).with('gh', 'release', 'upload', 'v1.2.3', '--clobber', any_args)
      end

      it 'reuses a hosted release asset with the same digest' do
        metadata[:assets] << { name: 'tool.tar.gz', digest: "sha256:#{Digest::SHA256.hexdigest('tool')}" }
        publisher.publish!(release, artifacts: [artifact], assets: assets)
        expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
      end

      it 'refuses to replace a differing hosted release asset before uploading anything' do
        metadata[:assets] = [{ name: 'tool.tar.gz', digest: "sha256:#{'0' * 64}" }]
        expect { publisher.publish!(release, artifacts: [artifact], assets: assets) }
          .to raise_error(/asset tool.tar.gz differs from the retained file; refusing to replace it/)
        expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
      end
    end

    it 'uploads missing assets with replacement enabled for retry-safe publication' do
      metadata[:assets] = []
      publisher.publish!(release, artifacts: [artifact])
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'upload', 'v1.2.3', '--clobber', '--repo', 'example/gem', artifact)
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', 'create', any_args)
    end

    it 'downloads and hashes assets when GitHub does not provide a digest' do
      metadata[:assets] = [{ name: File.basename(artifact), id: 7 }]
      allow(Open3).to receive(:capture3).with('gh', 'api', 'repos/example/gem/releases/assets/7', '--header', 'Accept: application/octet-stream').and_return(['gem', '', status])
      publisher.publish!(release, artifacts: [artifact])
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
    end

    it 'replaces differing metadata and assets, then treats matching outputs as complete' do
      metadata[:prerelease] = true
      metadata[:assets].first[:digest] = "sha256:#{'0' * 64}"
      allow(Open3).to receive(:capture3).with('gh', 'release', 'edit', any_args) do
        metadata[:prerelease] = false
        ['', '', status]
      end
      allow(Open3).to receive(:capture3).with('gh', 'release', 'upload', any_args) do
        metadata[:assets].first[:digest] = "sha256:#{Digest::SHA256.file(artifact).hexdigest}"
        ['', '', status]
      end
      2.times { publisher.publish!(release, artifacts: [artifact]) }
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'edit', any_args).once
      expect(Open3).to have_received(:capture3).with('gh', 'release', 'upload', 'v1.2.3', '--clobber', '--repo', 'example/gem', artifact).once
    end

    context 'with notes that a person edited' do
      def noted
        RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: release.date, notes: 'Changelog notes')
      end

      before { metadata[:body] = 'Edited notes' }

      it 'keeps the notes' do
        publisher.publish!(noted, artifacts: [artifact])
        expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
      end

      it 'corrects a wrong flag without writing the notes' do
        metadata[:prerelease] = true
        publisher.publish!(noted, artifacts: [artifact])
        expect(Open3).to have_received(:capture3).with('gh', 'release', 'edit', 'v1.2.3', '--title', 'v1.2.3', '--draft=false', '--prerelease=false', '--repo', 'example/gem')
      end
    end

    it 'rejects a conflicting tag rather than editing a different release' do
      metadata[:tag_name] = 'v9.9.9'
      expect { publisher.publish!(release, artifacts: [artifact]) }.to raise_error(/conflicts/)
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
    end

    it 'reports failed metadata updates without attempting asset uploads' do
      metadata[:draft] = true
      allow(Open3).to receive(:capture3).with('gh', 'release', 'edit', any_args).and_return(['', 'forbidden', instance_double(Process::Status, success?: false)])
      expect { publisher.publish!(release, artifacts: [artifact]) }.to raise_error(/update failed.*forbidden/)
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', 'upload', any_args)
    end

    it 'fails closed on permission and network errors rather than creating a duplicate' do
      allow(Open3).to receive(:capture3).with('gh', 'api', '--include', anything).and_return(["HTTP/2.0 403 Forbidden\n\n{}", 'Forbidden', status])
      expect { publisher.publish!(release) }.to raise_error(/HTTP 403/)
      allow(Open3).to receive(:capture3).with('gh', 'api', '--include', anything).and_return(['', 'connection reset', instance_double(Process::Status, success?: false)])
      expect { publisher.publish!(release) }.to raise_error(/connection reset/)
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
    end

    it 'refuses duplicate assets and failed or unverifiable asset downloads without writing' do
      metadata[:assets] *= 2
      expect { publisher.publish!(release, artifacts: [artifact]) }.to raise_error(/duplicate asset/)
      metadata[:assets] = [{ name: File.basename(artifact) }]
      expect { publisher.publish!(release, artifacts: [artifact]) }.to raise_error(/cannot be verified/)
      metadata[:assets].first[:id] = 7
      allow(Open3).to receive(:capture3).with('gh', 'api', 'repos/example/gem/releases/assets/7', '--header', 'Accept: application/octet-stream').and_return(['', 'connection reset', instance_double(Process::Status, success?: false)])
      expect { publisher.publish!(release, artifacts: [artifact]) }.to raise_error(/download failed/)
      expect(Open3).not_to have_received(:capture3).with('gh', 'release', any_args)
    end
  end
end
