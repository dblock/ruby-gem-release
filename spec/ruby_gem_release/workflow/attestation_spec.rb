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
    expect { attestation.write!([files.first, copy]) }.to raise_error(RuntimeError, 'Attestation subjects must have distinct file names: example-1.2.3.gem')
    spaced = File.join(directory, 'gem with spaces.gem').tap { |path| File.write(path, 'gem') }
    expect { attestation.write!([spaced]) }.to raise_error(RuntimeError, 'Attestation subjects must have names without whitespace: "gem with spaces.gem"')
    expect { attestation.write!([]) }.to raise_error(ArgumentError, /at least one file/)
    expect { attestation('RUNNER_TEMP' => '').write!(files) }.to raise_error(RuntimeError, /requires a release data directory/)
    expect(File).not_to exist(subjects)
  end

  it 'checks nothing unless this attempt attested the files', :aggregate_failures do
    expect(attestation.attested?).to be(false)
    expect(attestation('RELEASE_ATTESTATIONS' => '').attested?).to be(false)
    expect(attestation('RELEASE_ATTESTATIONS' => 'build-provenance').attested?).to be(true)
    expect { attestation('RELEASE_ATTESTATIONS' => 'true').attested? }.to raise_error(ArgumentError, 'unknown attestation kinds: true; use build-provenance')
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
    expect { verifier.verify!(files) }.to raise_error(RuntimeError, 'Release files differ from the attested build provenance subjects: example-1.2.3.assets.json, example-1.2.3.gem')
    expect { verifier.verify!(files.drop(1).first(2)) }.to raise_error(RuntimeError, /subjects: example-1.2.3.gem\z/)
  end

  it 'fails when the subjects are missing or malformed', :aggregate_failures do
    verifier = attestation('RELEASE_ATTESTATIONS' => 'build-provenance')
    expect { verifier.verify!(files) }.to raise_error(RuntimeError, /subjects are missing/)
    File.write(subjects, "not a checksum\n")
    expect { verifier.verify!(files) }.to raise_error(RuntimeError, /subjects are invalid: "not a checksum"/)
  end
end
