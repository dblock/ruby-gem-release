# frozen_string_literal: true

require 'spec_helper'
require 'digest'
require 'tmpdir'
require 'ruby-gem-release/execution_provider/github'
require 'ruby-gem-release/workflow/attestation'

RSpec.describe RubyGemRelease::Workflow::Attestation do
  let(:directory) { Dir.mktmpdir }
  let(:files) do
    { 'example-1.2.3.gem' => 'gem', 'example-1.2.3-java.gem' => 'java gem', 'example.tar.gz' => 'asset', 'example-1.2.3.assets.json' => '{}' }.map do |name, bytes|
      File.join(directory, name).tap { |path| File.binwrite(path, bytes) }
    end
  end
  let(:subjects) { File.join(directory, 'release-attestation-subjects.txt') }

  after { FileUtils.remove_entry(directory) }

  def attestation(environment = {})
    described_class.new(provider: RubyGemRelease::ExecutionProvider::GitHub.new(environment: { 'RUNNER_TEMP' => directory }.merge(environment)))
  end

  def write(paths)
    expect { attestation.write!(paths) }.to output(/subjects/).to_stdout
  end

  def line(name, bytes)
    "#{Digest::SHA256.hexdigest(bytes)}  #{name}\n"
  end

  it 'writes every file as a checksums line named as it is published, in order, and lists them', :aggregate_failures do
    expect { expect(attestation.write!(files)).to eq(subjects) }.to output(/subjects \(4\):\n  example-1.2.3.gem sha256:\h{64}\n  example-1.2.3-java.gem /).to_stdout
    expect(File.read(subjects)).to eq(line('example-1.2.3.gem', 'gem') + line('example-1.2.3-java.gem', 'java gem') +
                                      line('example.tar.gz', 'asset') + line('example-1.2.3.assets.json', '{}'))
  end

  it 'rejects duplicate file names, names with whitespace, an empty list, and a missing data directory', :aggregate_failures do
    other = File.join(directory, 'other').tap { |path| FileUtils.mkdir_p(path) }
    copy = File.join(other, 'example-1.2.3.gem').tap { |path| File.write(path, 'copy') }
    expect { attestation.write!([files.first, copy]) }.to raise_error(RuntimeError, 'Attestation subjects must have distinct file names: example-1.2.3.gem.')
    spaced = File.join(directory, 'gem with spaces.gem').tap { |path| File.write(path, 'gem') }
    expect { attestation.write!([spaced]) }.to raise_error(RuntimeError, 'Attestation subjects must have names without whitespace: "gem with spaces.gem".')
    expect { attestation.write!([]) }.to raise_error(ArgumentError, /at least one file/)
    expect { attestation('RUNNER_TEMP' => '').write!(files) }.to raise_error(RuntimeError, /requires a release data directory/)
    expect(File).not_to exist(subjects)
  end

  it 'checks nothing unless this attempt attested the files', :aggregate_failures do
    expect(attestation.attested?).to be(false)
    expect(attestation('RELEASE_ATTESTATIONS' => '').attested?).to be(false)
    expect(attestation('RELEASE_ATTESTATIONS' => 'build-provenance').attested?).to be(true)
    expect { attestation('RELEASE_ATTESTATIONS' => 'true').attested? }.to raise_error(ArgumentError, 'unknown attestation kinds: true; use build-provenance, sbom')
    expect { attestation('RELEASE_ATTESTATIONS' => '').verify!(files) }.not_to output.to_stdout
  end

  it 'reports the attestation when the files about to be published are the attested ones' do
    write(files)
    verifier = attestation('RELEASE_ATTESTATIONS' => 'build-provenance', 'RELEASE_ATTESTATION_URL' => 'https://github.com/owner/example/attestations/1')
    expect { verifier.verify!(files) }.to output("Publishing 4 files with build provenance attestation https://github.com/owner/example/attestations/1.\n").to_stdout
  end

  it 'fails, naming the files, when a file changed, is missing, or was not attested', :aggregate_failures do
    write(files.first(3))
    verifier = attestation('RELEASE_ATTESTATIONS' => 'build-provenance')
    File.write(files.first, 'rebuilt')
    expect { verifier.verify!(files) }.to raise_error(RuntimeError, 'The release differs from the attested subjects: example-1.2.3.assets.json, example-1.2.3.gem. Nothing was published.')
    expect { verifier.verify!(files.drop(1).first(2)) }.to raise_error(RuntimeError, /subjects: example-1.2.3.gem\. Nothing was published\.\z/)
  end

  it 'lists images after the files by their index digest, and refuses a changed, missing, or added image', :aggregate_failures do
    images = { 'ghcr.io/acme/widget' => 'a' * 64 }
    expect { attestation.write!(files.first(1), images: images) }.to output(%r{subjects \(2\):.*ghcr.io/acme/widget sha256:a{64}}m).to_stdout
    expect(File.read(subjects)).to eq("#{line('example-1.2.3.gem', 'gem')}#{'a' * 64}  ghcr.io/acme/widget\n")
    verifier = attestation('RELEASE_ATTESTATIONS' => 'build-provenance')
    expect { verifier.verify!(files.first(1), images: images) }.to output("Publishing 1 file and 1 image with build provenance attestation.\n").to_stdout
    [{}, { 'ghcr.io/acme/widget' => 'b' * 64 }].each do |changed|
      expect { verifier.verify!(files.first(1), images: changed) }.to raise_error(%r{subjects: ghcr.io/acme/widget\. Nothing was published\.\z})
    end
    expect { verifier.verify!(files.first(1), images: images.merge('docker.io/acme/widget' => 'a' * 64)) }.to raise_error(%r{subjects: docker.io/acme/widget\. })
  end

  it 'accepts at most the number of subjects that one attestation holds', :aggregate_failures do
    images = (1..1023).to_h { |number| ["ghcr.io/acme/widget#{number}", 'a' * 64] }
    expect { attestation.write!(files.first(1), images: images) }.to output(/subjects \(1024\)/).to_stdout
    File.delete(subjects)
    expect { attestation.write!(files.first(2), images: images) }.to raise_error('The release has 1025 attestation subjects, but one attestation holds at most 1024.')
    expect(File).not_to exist(subjects)
  end

  it 'refuses a requested kind that this attempt did not attest', :aggregate_failures do
    expect { attestation('INPUT_ATTESTATIONS' => 'build-provenance', 'RELEASE_ATTESTATIONS' => '').check_requested! }
      .to raise_error('attestations asks for build-provenance, but the attestation step produced no such attestation. Nothing was published.')
    expect { attestation('INPUT_ATTESTATIONS' => 'build-provenance', 'RELEASE_ATTESTATIONS' => 'build-provenance').check_requested! }.not_to raise_error
    expect { attestation('INPUT_ATTESTATIONS' => '').check_requested! }.not_to raise_error
    { 'sbom' => '', 'build-provenance sbom' => ' build-provenance ' }.each do |requested, made|
      expect { attestation('INPUT_ATTESTATIONS' => requested, 'RELEASE_ATTESTATIONS' => made).check_requested! }.to raise_error(/asks for sbom, but the attestation step/)
    end
    expect { attestation('INPUT_ATTESTATIONS' => 'sbom build-provenance', 'RELEASE_ATTESTATIONS' => ' sbom').check_requested! }.to raise_error(/asks for build-provenance, but/)
  end

  it 'checks the subjects when only the SBOM was attested, and names each attestation that was made', :aggregate_failures do
    write(files.first(1))
    urls = { 'RELEASE_ATTESTATION_URL' => 'https://example.com/1', 'RELEASE_SBOM_ATTESTATION_URL' => 'https://example.com/2' }
    { ' sbom' => 'SBOM attestation https://example.com/2',
      'build-provenance sbom' => 'build provenance attestation https://example.com/1 and SBOM attestation https://example.com/2' }.each do |kinds, text|
      expect { attestation('RELEASE_ATTESTATIONS' => kinds, **urls).verify!(files.first(1)) }.to output("Publishing 1 file with #{text}.\n").to_stdout
    end
    File.write(files.first, 'rebuilt')
    expect { attestation('RELEASE_ATTESTATIONS' => ' sbom').verify!(files.first(1)) }.to raise_error(/differs from the attested subjects: example-1.2.3.gem\. Nothing/)
  end

  it 'copies the SBOM to the path that is signed, and never leaves the copy of an earlier attempt', :aggregate_failures do
    copy = File.join(directory, 'release-attestation-sbom.json')
    sbom = attestation('INPUT_ATTESTATIONS' => 'sbom')
    expect { sbom.write!(files, sbom: files[2]) }.to output(/subjects/).to_stdout
    expect(File.read(copy)).to eq('asset')
    File.delete(subjects)
    expect { sbom.write!(files) }.to raise_error('attestations asks for sbom, but the release has no SBOM.')
    expect([copy, subjects].map { |path| File.exist?(path) }).to eq([false, false])
  end

  it 'fails when the subjects are missing or malformed', :aggregate_failures do
    verifier = attestation('RELEASE_ATTESTATIONS' => 'build-provenance')
    expect { verifier.verify!(files) }.to raise_error(RuntimeError, /subjects are missing/)
    File.write(subjects, "not a checksum\n")
    expect { verifier.verify!(files) }.to raise_error(RuntimeError, /subjects are invalid: "not a checksum"/)
  end
end
