# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/sbom'
require 'ruby-gem-release/release'
require 'tmpdir'

RSpec.describe RubyGemRelease::Sbom do
  let(:root) { Dir.mktmpdir('sbom-root-') }
  let(:data) { Dir.mktmpdir('sbom-data-') }
  let(:release) { RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: Date.new(2026, 12, 18)) }
  let(:sbom) { described_class.new('pkg/sbom.json', root: root, directory: data) }

  before do
    git('init', '--quiet', '-b', 'master')
    git('config', 'maintenance.auto', 'false')
    commit
    FileUtils.mkdir_p(File.join(root, 'pkg'))
    write(spdx)
  end

  after { [root, data].each { |directory| FileUtils.remove_entry(directory) } }

  def git(*)
    output, error, status = Open3.capture3('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', '-c', 'commit.gpgsign=false', *, chdir: root)
    raise error unless status.success?

    output.strip
  end

  def spdx
    { 'spdxVersion' => 'SPDX-2.3', 'SPDXID' => 'SPDXRef-DOCUMENT' }
  end

  def cyclonedx
    { 'bomFormat' => 'CycloneDX', 'serialNumber' => 'urn:uuid:3e671687-395b-41f5-a30f-a58921a69b79', 'specVersion' => '1.6' }
  end

  def source = File.join(root, 'pkg', 'sbom.json')
  def retained = File.join(data, 'release-assets', 'sbom.json')
  def record = File.join(data, 'release-sbom.json')

  def commit
    git('commit', '--quiet', '--allow-empty', '-m', 'Commit')
  end

  def write(document)
    File.write(source, document.is_a?(String) ? document : JSON.generate(document))
  end

  def build(**)
    described_class.new('pkg/sbom.json', root: root, directory: data).build!(release, name: 'example', **)
  end

  it 'accepts a path inside the repository, with or without ./', :aggregate_failures do
    expect(described_class.new('./pkg/sbom.json').path).to eq('pkg/sbom.json')
    [nil, true, '', '/etc/sbom.json', '~/sbom.json', '../sbom.json', 'pkg/../sbom.json', 'pkg//sbom.json', 'pkg/', '.git/sbom.json', "pkg/sbom\n.json", 'pkg\\sbom.json'].each do |path|
      expect { described_class.new(path) }.to raise_error(ArgumentError, "sbom must be the path of a file inside the repository, not #{path.inspect}.")
    end
  end

  it 'refuses a file name that GitHub changes or that the release uses itself', :aggregate_failures do
    expect { described_class.new('pkg/my sbom.json') }.to raise_error(ArgumentError, /must use only letters.*not "my sbom.json"\.\z/)
    %w[release.json example-1.2.3.assets.json example.gem].each do |name|
      expect { described_class.new("pkg/#{name}") }.to raise_error(ArgumentError, "The sbom file name #{name} is reserved for the release's own files.")
    end
    expect { build(reserved: ['sbom.json']) }.to raise_error('The SBOM sbom.json has the name of a gem that the release publishes.')
  end

  it 'accepts SPDX 2 JSON and CycloneDX JSON', :aggregate_failures do
    [spdx, spdx.merge('spdxVersion' => 'SPDX-2.2'), cyclonedx].each do |document|
      write(document)
      expect { sbom.check_source! }.not_to raise_error
    end
  end

  it 'refuses any other document', :aggregate_failures do
    [[], 'text', {}, spdx.merge('spdxVersion' => 'SPDX-3.0'), spdx.except('SPDXID'), cyclonedx.except('serialNumber'), cyclonedx.except('specVersion'), cyclonedx.merge('bomFormat' => 'Other')].each do |document|
      write(JSON.generate(document))
      expect { sbom.check_source! }.to raise_error('The SBOM pkg/sbom.json must be SPDX 2 JSON with spdxVersion and SPDXID, or CycloneDX JSON with bomFormat, serialNumber, and specVersion.')
    end
    ['', '{', "\xff"].each do |bytes|
      write(bytes)
      expect { sbom.check_source! }.to raise_error('The SBOM pkg/sbom.json is not valid JSON.')
    end
  end

  it 'accepts 16 MiB and refuses one byte more', :aggregate_failures do
    write(JSON.generate(spdx).ljust(16 * 1024 * 1024))
    expect { sbom.check_source! }.not_to raise_error
    write(JSON.generate(spdx).ljust((16 * 1024 * 1024) + 1))
    expect { sbom.check_source! }.to raise_error('The SBOM pkg/sbom.json is larger than 16 MiB, the most that can be signed.')
  end

  it 'refuses a missing file, a directory, a link, and a file reached through a link', :aggregate_failures do
    File.rename(source, File.join(root, 'real.json'))
    expect { sbom.check_source! }.to raise_error('The SBOM pkg/sbom.json is missing. Write it before the release assets are built.')
    File.symlink('../real.json', source)
    expect { sbom.check_source! }.to raise_error(/must be a regular file, not a symbolic link or a directory\./)
    File.delete(source)
    Dir.mkdir(source)
    expect { sbom.check_source! }.to raise_error(/must be a regular file/)
    FileUtils.mkdir_p(File.join(root, 'other'))
    File.rename(File.join(root, 'real.json'), File.join(root, 'other', 'sbom.json'))
    File.symlink('other', File.join(root, 'linked'))
    expect { described_class.new('linked/sbom.json', root: root).check_source! }.to raise_error('The SBOM linked/sbom.json must stay inside the repository, without symbolic links.')
  end

  it 'publishes the retained bytes after the project wrote another SBOM', :aggregate_failures do
    expect(build).to eq([retained])
    write(cyclonedx)
    expect(build).to eq([retained])
    expect(JSON.parse(File.read(retained))).to eq(spdx)
    expect(sbom.retained(sbom.artifacts(release))).to eq(retained)
  end

  it 'uses a temporary directory without a release data directory' do
    path = described_class.new('pkg/sbom.json', root: root).build!(release, name: 'example').first
    expect(File.read(path)).to eq(JSON.generate(spdx))
  ensure
    FileUtils.rm_rf(File.dirname(path, 2)) if path
  end

  it 'refuses a retained copy of another commit, release, or gem', :aggregate_failures do
    build
    expect { sbom.build!(release, name: 'other') }.to raise_error(/The retained SBOM belongs to example 1.2.3 \h{40}, not other 1.2.3 \h{40}\. Remove .* to retain it again\.\z/)
    expect { sbom.artifacts(release.with_version('1.2.4')) }.to raise_error(/belongs to 1.2.3, not 1.2.4\./)
    git('commit', '--quiet', '--allow-empty', '-m', 'Next')
    expect { build }.to raise_error(/The retained SBOM belongs to example 1.2.3/)
  end

  it 'refuses a retained copy that changed or is gone, and a record that is invalid or missing', :aggregate_failures do
    expect { sbom.artifacts(release) }.to raise_error('The SBOM sbom.json was not retained.')
    build
    File.write(retained, JSON.generate(cyclonedx))
    expect { build }.to raise_error('The retained SBOM changed: sbom.json.')
    File.delete(retained)
    expect { build }.to raise_error(/The SBOM sbom.json is missing/)
    ['{}', '{'].each do |bytes|
      File.write(record, bytes)
      expect { build }.to raise_error("The record of the retained SBOM is invalid: #{record}.")
    end
  end

  it 'refuses files that it did not retain', :aggregate_failures do
    FileUtils.mkdir_p(File.dirname(retained))
    File.write(retained, '{}')
    expect { build }.to raise_error(/is not empty and has no SBOM record\. Remove it to build the release again\./)
    expect { sbom.retained(['other.json']) }.to raise_error(/do not hold the SBOM sbom.json\./)
  end

  it 'reports a Git failure' do
    FileUtils.rm_rf(File.join(root, '.git'))
    expect { build }.to raise_error(/\AGit command failed: .*\.\z/m)
  end
end
