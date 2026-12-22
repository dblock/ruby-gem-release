# frozen_string_literal: true

require 'spec_helper'
require 'digest'
require 'tmpdir'
require 'ruby-gem-release/execution_provider/github'
require 'ruby-gem-release/workflow/recovery_artifact'

RSpec.describe RubyGemRelease::Workflow::RecoveryArtifact do
  let(:directory) { Dir.mktmpdir }
  let(:environment) do
    { 'RUNNER_TEMP' => directory, 'RELEASE_VERSION' => '1.2.3', 'GITHUB_RUN_ID' => '42', 'GITHUB_RUN_ATTEMPT' => '2', 'GITHUB_REPOSITORY' => 'owner/example' }
  end
  let(:retained) { { 'release.gem' => "gem\x00bytes".b, 'release.json' => '{"name":"example"}', 'release.bundle' => 'bundle', 'release-assets/example.tar.gz' => 'asset' } }
  let(:api) { instance_double(RubyGemRelease::GitHubAPI) }

  before do
    retained.each do |relative, bytes|
      FileUtils.mkdir_p(File.dirname(File.join(directory, relative)))
      File.binwrite(File.join(directory, relative), bytes)
    end
  end

  after { FileUtils.remove_entry(directory) }

  def metadata(zip, changes)
    { 'id' => 7, 'name' => 'release-gem-1.2.3-42-2', 'workflow_run' => { 'id' => 42 }, 'expired' => false,
      'size_in_bytes' => zip.bytesize, 'digest' => "sha256:#{Digest::SHA256.hexdigest(zip)}" }.merge(changes).compact
  end

  # Serves the ZIP of entries, and its metadata with any changes, through the API double.
  def artifact(entries = retained, zip: RubyGemRelease::Download::Zip.write(entries), provider_environment: environment, missing: false, **changes)
    allow(api).to receive(:get).with('actions/artifacts/7').and_return(missing ? nil : metadata(zip, changes))
    allow(api).to receive(:download).and_return(zip)
    described_class.new(provider: github(provider_environment), api: api)
  end

  def github(values)
    RubyGemRelease::ExecutionProvider::GitHub.new(environment: values)
  end

  it 'downloads the uploaded artifact by ID and checks every retained file', :aggregate_failures do
    expect { artifact.verify!(id: '7') }.to output("Verified recovery artifact release-gem-1.2.3-42-2 before publication.\n").to_stdout
    expect(api).to have_received(:get).with('actions/artifacts/7').ordered
    expect(api).to have_received(:download).with('actions/artifacts/7/zip', accept: 'application/vnd.github+json').ordered
  end

  it 'reads a deflated ZIP, as actions/upload-artifact writes it' do
    expect { artifact(zip: RubyGemRelease::Download::Zip.write_deflated(retained)).verify!(id: 7) }.to output(/Verified/).to_stdout
  end

  it 'names the missing permission when GitHub refuses the request', :aggregate_failures do
    verifier = artifact
    allow(api).to receive(:get).and_raise(RuntimeError, 'GitHub API request failed (HTTP 403): Resource not accessible by integration')
    expect { verifier.verify!(id: 7) }.to raise_error(RuntimeError, /HTTP 403.*needs the actions: read permission/)
    allow(api).to receive(:get).and_raise(RuntimeError, 'GitHub API request failed (HTTP 500)')
    expect { verifier.verify!(id: 7) }.to raise_error(RuntimeError, 'GitHub API request failed (HTTP 500)')
  end

  it 'reads the API of the current repository through gh by default' do
    allow(RubyGemRelease::GitHubAPI).to receive(:new).and_call_original
    described_class.new(provider: github(environment))
    expect(RubyGemRelease::GitHubAPI).to have_received(:new).with(repository: 'owner/example')
  end

  it 'accepts an artifact without a digest' do
    expect { artifact('digest' => nil).verify!(id: 7) }.to output(/Verified/).to_stdout
  end

  it 'finds the retained files under a parent directory, where extra preserved paths root the artifact' do
    entries = retained.transform_keys { |relative| "#{File.basename(directory)}/#{relative}" }.merge('checkout/pkg/extra.txt' => 'extra')
    expect { artifact(entries).verify!(id: 7) }.to output(/Verified/).to_stdout
  end

  context 'without release assets or a bundle, as in a reviewed release' do
    let(:retained) { { 'release.gem' => 'gem', 'release.json' => '{}' } }

    it 'checks only the retained files' do
      expect { artifact.verify!(id: 7) }.to output(/Verified/).to_stdout
    end
  end

  it 'requires a numeric artifact ID before any request', :aggregate_failures do
    verifier = artifact
    ['', '0', 'abc', nil].each do |id|
      expect { verifier.verify!(id: id) }.to raise_error(RuntimeError, /RELEASE_ARTIFACT_ID/)
    end
    expect(api).not_to have_received(:get)
  end

  it 'requires the run identity, version, and repository', :aggregate_failures do
    %w[GITHUB_RUN_ID GITHUB_RUN_ATTEMPT RELEASE_VERSION].each do |name|
      expect { artifact(provider_environment: environment.merge(name => '')).verify!(id: 7) }.to raise_error(RuntimeError, /#{name}/)
    end
    expect { described_class.new(provider: github(environment.merge('GITHUB_REPOSITORY' => 'bad'))) }
      .to raise_error(RuntimeError, /GITHUB_REPOSITORY/)
  end

  context 'when GitHub does not see the uploaded artifact yet' do
    let(:zip) { RubyGemRelease::Download::Zip.write(retained) }

    before { allow(Kernel).to receive(:sleep) }

    def unseen = 'GitHub download failed: gh: Not Found (HTTP 404)'

    it 'reads the metadata again after a delay', :aggregate_failures do
      verifier = artifact(zip: zip)
      allow(api).to receive(:get).and_return(nil, nil, metadata(zip, {}))
      expect { verifier.verify!(id: 7) }.to output(/Verified/).to_stdout
      expect(api).to have_received(:get).exactly(3).times
      expect(Kernel).to have_received(:sleep).with(5).twice
    end

    it 'fails after six metadata attempts', :aggregate_failures do
      expect { artifact(missing: true).verify!(id: 7) }.to raise_error(RuntimeError, 'Recovery artifact 7 was not found')
      expect(api).to have_received(:get).exactly(6).times
      expect(api).not_to have_received(:download)
      expect(Kernel).to have_received(:sleep).with(5).exactly(5).times
    end

    it 'downloads the ZIP again after a delay', :aggregate_failures do
      verifier = artifact(zip: zip)
      responses = [unseen, unseen]
      allow(api).to receive(:download) { responses.empty? ? zip : raise(responses.shift) }
      expect { verifier.verify!(id: 7) }.to output(/Verified/).to_stdout
      expect(api).to have_received(:download).exactly(3).times
      expect(Kernel).to have_received(:sleep).with(5).twice
    end

    it 'fails after six download attempts', :aggregate_failures do
      verifier = artifact
      allow(api).to receive(:download).and_raise(RuntimeError, unseen)
      expect { verifier.verify!(id: 7) }.to raise_error(RuntimeError, unseen)
      expect(api).to have_received(:download).exactly(6).times
    end

    it 'does not retry other failures', :aggregate_failures do
      verifier = artifact
      allow(api).to receive(:download).and_raise(RuntimeError, 'GitHub download failed: gh: Forbidden (HTTP 403)')
      expect { verifier.verify!(id: 7) }.to raise_error(RuntimeError, /needs the actions: read permission/)
      expect { artifact('name' => 'other').verify!(id: 7) }.to raise_error(RuntimeError, /is not release-gem/)
      expect { artifact('digest' => "sha256:#{'0' * 64}").verify!(id: 7) }.to raise_error(RuntimeError, /differs from its digest/)
      expect { artifact(retained.merge('release.gem' => 'other')).verify!(id: 7) }.to raise_error(RuntimeError, /differs from the retained/)
      expect(Kernel).not_to have_received(:sleep)
    end
  end

  {
    'another ID' => { 'id' => 8 },
    'another name' => { 'name' => 'release-gem-1.2.3-42-1' },
    'another run' => { 'workflow_run' => { 'id' => 41 } },
    'an expired artifact' => { 'expired' => true },
    'an empty artifact' => { 'size_in_bytes' => 0 },
    'a missing size' => { 'size_in_bytes' => nil }
  }.each do |label, change|
    it "rejects #{label} before downloading", :aggregate_failures do
      verifier = artifact(**change)
      expect { verifier.verify!(id: 7) }.to raise_error(RuntimeError, /is not release-gem-1\.2\.3-42-2 of this run and attempt/)
      expect(api).not_to have_received(:download)
    end
  end

  it 'rejects a download of another size or digest', :aggregate_failures do
    zip = RubyGemRelease::Download::Zip.write(retained)
    expect { artifact(zip: zip, 'size_in_bytes' => zip.bytesize + 1).verify!(id: 7) }.to raise_error(RuntimeError, 'Recovery artifact download differs from its reported size')
    expect { artifact('digest' => "sha256:#{'0' * 64}").verify!(id: 7) }.to raise_error(RuntimeError, 'Recovery artifact download differs from its digest')
    expect { artifact('digest' => 'md5:abc').verify!(id: 7) }.to raise_error(RuntimeError, 'Recovery artifact has an invalid digest')
  end

  it 'rejects a corrupt ZIP' do
    expect { artifact(zip: 'not a zip'.b).verify!(id: 7) }.to raise_error(RuntimeError, /Recovery artifact is not a valid ZIP/)
  end

  it 'rejects a missing retained file' do
    expect { artifact(retained.except('release.bundle')).verify!(id: 7) }
      .to raise_error(RuntimeError, 'Recovery artifact is missing the retained files: release.gem, release.json, release.bundle, release-assets/example.tar.gz')
  end

  it 'rejects different bytes' do
    expect { artifact(retained.merge('release.gem' => 'other gem')).verify!(id: 7) }.to raise_error(RuntimeError, 'Recovery artifact differs from the retained release.gem')
  end

  it 'rejects a link instead of a file' do
    expect { artifact(retained.merge('release.json' => [retained.fetch('release.json'), 0o120777])).verify!(id: 7) }
      .to raise_error(RuntimeError, "Recovery artifact contains release.json that isn't a regular file")
  end

  it 'rejects an unexpected release asset' do
    expect { artifact(retained.merge('release-assets/other.zip' => 'other')).verify!(id: 7) }
      .to raise_error(RuntimeError, 'Recovery artifact contains unexpected release assets: release-assets/other.zip')
  end

  context 'without retained files' do
    let(:retained) { {} }

    it 'fails' do
      expect { artifact({ 'release.gem' => 'gem' }).verify!(id: 7) }.to raise_error(RuntimeError, /No retained release files/)
    end
  end
end
