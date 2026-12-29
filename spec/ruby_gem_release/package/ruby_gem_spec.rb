# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/package/ruby_gem'
require 'ruby-gem-release/package/content_audit'
require 'ruby-gem-release/package/prebuilt'
require 'tmpdir'

RSpec.describe RubyGemRelease::Package::RubyGem do
  let(:directory) { Dir.mktmpdir }
  let(:artifacts) { File.join(directory, 'artifacts') }
  let(:package) { described_class.new(gemspec: 'fixture.gemspec', directory: artifacts) }
  let(:release) { RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: Date.today) }

  around do |example|
    original = ENV.to_h
    ENV.delete('GEMSPEC_PATH')
    ENV.delete('SOURCE_DATE_EPOCH')
    Dir.chdir(directory) { example.run }
  ensure
    ENV.replace(original)
    FileUtils.remove_entry(directory)
  end

  before do
    File.write('fixture.gemspec', <<~RUBY)
      require_relative 'version'
      Gem::Specification.new do |spec|
        spec.name = 'release-fixture'
        spec.version = VERSION
        spec.summary = 'Release fixture'
        spec.authors = ['Fixture']
        spec.files = ['version.rb']
      end
    RUBY
    File.write('version.rb', "VERSION = '1.2.3'\n")
  end

  it 'creates its default temporary directory only when artifacts are first used', :aggregate_failures do
    ENV.delete('RELEASE_DATA_DIR')
    temporary = File.join(directory, 'default')
    allow(Dir).to receive(:mktmpdir).with('ruby-gem-release-').and_return(temporary)
    package = described_class.new(gemspec: 'fixture.gemspec')
    expect(Dir).not_to have_received(:mktmpdir)
    expect(package.built?(release)).to be(false)
    expect(package.directory).to eq(temporary)
    expect(Dir).to have_received(:mktmpdir).once
  end

  it 'builds a real archive and reopens the same verified artifact', :aggregate_failures do
    path = package.build!(release)
    reopened = described_class.new(gemspec: 'fixture.gemspec', directory: artifacts)
    expect(reopened.artifact(release)).to eq(path)
    expect(Gem::Package.new(path).spec.version.to_s).to eq('1.2.3')
    expect(File.binread(path)).to eq(File.binread(File.join(artifacts, 'release.gem')))
  end

  it 'signs the gem when the gemspec signs only for the gem command' do
    key = Gem::Security.create_key('rsa')
    File.write('key.pem', key.to_pem)
    File.write('cert.pem', Gem::Security.create_cert_email('fixture@example.com', key).to_pem)
    guard = "spec.signing_key = 'key.pem' if $0 =~ /gem\\z/\n  spec.cert_chain = ['cert.pem']"
    File.write('fixture.gemspec', File.read('fixture.gemspec').sub('spec.version = VERSION') { |line| "#{line}\n  #{guard}" })
    entries = File.open(package.build!(release), 'rb') { |io| Gem::Package::TarReader.new(io).map(&:full_name) }
    expect(entries).to include('metadata.gz.sig', 'data.tar.gz.sig', 'checksums.yaml.gz.sig')
  end

  it 'shows the gemspec the program and arguments of the gem command', :aggregate_failures do
    File.write('fixture.gemspec', "require 'json'\nFile.write('seen.json', JSON.generate([$0, *ARGV]))\n#{File.read('fixture.gemspec')}")
    package.build!(release)
    program, *arguments = JSON.parse(File.read('seen.json'))
    expect(File.basename(program)).to eq('gem')
    expect(arguments).to eq(['build', package.gemspec, '--output', File.join(artifacts, 'release.gem')])
  end

  it 'uses the built archive identity after custom preparation' do
    File.write('fixture.gemspec', File.read('fixture.gemspec').sub('release-fixture', 'renamed-fixture'))
    path = package.build!(release)
    expect(File.basename(path)).to eq('renamed-fixture-1.2.3.gem')
    expect(Gem::Package.new(path).spec.name).to eq('renamed-fixture')
  end

  it 'retains Java platform identity in the filename and digest manifest' do
    File.write('fixture.gemspec', File.read('fixture.gemspec').sub('spec.version = VERSION', "spec.version = VERSION\n  spec.platform = 'java'"))
    path = package.build!(release)
    expect(File.basename(path)).to eq('release-fixture-1.2.3-java.gem')
    expect(JSON.parse(File.read(File.join(artifacts, 'release.json'))).fetch('platform')).to eq('java')
    reopened = described_class.new(gemspec: 'fixture.gemspec', directory: artifacts)
    expect(reopened.artifact(release)).to eq(path)
    manifest = JSON.parse(File.read(File.join(artifacts, 'release.json'))).merge('platform' => 'ruby')
    File.write(File.join(artifacts, 'release.json'), JSON.generate(manifest))
    expect { reopened.artifact(release) }.to raise_error(/metadata differs/)
  end

  it 'rebuilds reproducibly with a fixed timestamp instead of depending on a previous archive' do
    allow(Open3).to receive(:capture3).and_call_original
    path = package.build!(release)
    digest = Digest::SHA256.file(path).hexdigest
    File.write(File.join(artifacts, 'release.gem'), 'partial output')
    File.write(File.join(artifacts, 'release.json'), 'partial output')
    reopened = described_class.new(gemspec: 'fixture.gemspec', directory: artifacts)
    expect(reopened.build!(release)).to eq(path)
    expect(Digest::SHA256.file(path).hexdigest).to eq(digest)
    expect(Open3).to have_received(:capture3).with(hash_including('SOURCE_DATE_EPOCH' => '315619200'), Gem.ruby, '-rrubygems', '-e', anything, '1.2.3', 'build', anything, '--output', anything).twice
  end

  it 'refuses a manifest naming another gem even when its checksum matches' do
    package.build!(release)
    path = File.join(artifacts, 'release.json')
    manifest = JSON.parse(File.read(path)).merge('name' => 'different-gem')
    File.write(path, JSON.generate(manifest))
    reopened = described_class.new(gemspec: 'fixture.gemspec', directory: artifacts)
    expect { reopened.artifact(release) }.to raise_error(/metadata differs/)
  end

  it 'rejects an archive whose version differs from the release' do
    expect { package.build!(release.with_version('2.0.0')) }.to raise_error(/Built version 1.2.3 does not match 2.0.0/)
  end

  context 'when the gemspec reads the released version' do
    before { File.write('fixture.gemspec', File.read('fixture.gemspec').sub('spec.version = VERSION', "spec.version = ENV.fetch('RGR_RELEASE_VERSION', VERSION)")) }

    it 'builds the released version, while the version file keeps its own', :aggregate_failures do
      ENV['RGR_RELEASE_VERSION'] = '9.9.9'
      expect(package.version).to eq('1.2.3')
      path = package.build!(release.with_version('2.0.0'))
      expect(Gem::Package.new(path).spec.version.to_s).to eq('2.0.0')
      expect(File.basename(path)).to eq('release-fixture-2.0.0.gem')
      expect(File.read('version.rb')).to include('1.2.3')
      expect(ENV.fetch('RGR_RELEASE_VERSION')).to eq('9.9.9')
    end

    it 'leaves the lockfile alone when Bundler loads at startup', :aggregate_failures do
      File.write('Gemfile', "source 'https://rubygems.org'\ngemspec\n")
      lockfile = "PATH\n  remote: .\n  specs:\n    release-fixture (1.2.3)\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  release-fixture!\n"
      File.write('Gemfile.lock', lockfile)
      ENV.update('BUNDLE_GEMFILE' => File.expand_path('Gemfile'), 'BUNDLE_LOCKFILE' => File.expand_path('Gemfile.lock'), 'RUBYOPT' => '-rbundler/setup')
      expect(Gem::Package.new(package.build!(release.with_version('2.0.0'))).spec.version.to_s).to eq('2.0.0')
      expect(File.read('Gemfile.lock')).to include('release-fixture (1.2.3)')
      expect(File.read('Gemfile.lock')).not_to include('2.0.0')
    end
  end

  it 'rejects changed artifacts when reopening them', :aggregate_failures do
    package.build!(release)
    File.write(File.join(artifacts, 'release.gem'), 'changed')
    expect { package.artifact(release) }.to raise_error(/artifact changed/)
  end

  it 'reads a newly edited version without reusing loaded constants', :aggregate_failures do
    expect(package.version).to eq('1.2.3')
    File.write('version.rb', "VERSION = '2.0.0'\n")
    expect(package.version).to eq('2.0.0')
  end

  it 'rejects ambiguous specifications' do
    File.write('other.gemspec', '')
    expect { described_class.new(directory: artifacts) }.to raise_error(ArgumentError, /exactly one root gemspec/)
  end

  context 'with prebuilt manifest loading' do
    let(:manifest) { File.join(artifacts, 'release.json') }

    def load_prebuilt(**options)
      RubyGemRelease::Package::Prebuilt.from_manifest(manifest: manifest, name: 'release-fixture', version: '1.2.3', **options)
    end

    it 'loads the retained archive relative to the manifest without consulting the source' do
      path = package.build!(release)
      File.write('fixture.gemspec', "raise 'No rebuild allowed'\n")
      FileUtils.mkdir_p('elsewhere')
      loaded = Dir.chdir('elsewhere') do
        load_prebuilt(manifest: '../artifacts/release.json')
      end
      expect(File.realpath(loaded.artifact(release))).to eq(File.realpath(path))
    end

    %w[java x86_64-linux].each do |platform|
      it "loads the canonical #{platform} archive" do
        File.write('fixture.gemspec', File.read('fixture.gemspec').sub('spec.version = VERSION', "spec.version = VERSION\n  spec.platform = '#{platform}'"))
        path = package.build!(release)
        loaded = load_prebuilt(platform: platform)
        expect(loaded.artifact(release)).to eq(path)
        expect(loaded.artifacts(release)).to eq([path])
        expect(loaded.built?(release)).to be(true)
      end
    end

    it 'rejects missing or unexpected manifest identities before opening an archive' do
      package.build!(release)
      metadata = JSON.parse(File.read(manifest))
      invalid = [{ 'name' => 'other' }, { 'version' => '2.0.0' }, { 'platform' => 'java' }, { 'platform' => nil }]
      [*invalid.map { |changes| metadata.merge(changes) }, []].each do |value|
        File.write(manifest, JSON.generate(value))
        expect { load_prebuilt }.to raise_error(/Manifest metadata/)
      end
    end

    it 'uses the original digest once without replacing it from the archive or later manifest edits' do
      package.build!(release)
      metadata = JSON.parse(File.read(manifest))
      File.write(manifest, JSON.generate(metadata.merge('sha256' => '0' * 64)))
      loaded = load_prebuilt
      File.write(manifest, JSON.generate(metadata))
      expect { loaded.artifact(release) }.to raise_error(/artifact changed/)
    end

    it 'requires a valid manifest digest' do
      package.build!(release)
      metadata = JSON.parse(File.read(manifest))
      File.write(manifest, JSON.generate(metadata.reject { |key, _value| key == 'sha256' }))
      expect { load_prebuilt }.to raise_error(KeyError, /sha256/)
      File.write(manifest, JSON.generate(metadata.merge('sha256' => 'invalid')))
      expect { load_prebuilt }.to raise_error(ArgumentError, /SHA256/)
    end

    it 'does not discover another archive when the expected filename is missing', :aggregate_failures do
      File.delete(package.build!(release))
      loaded = load_prebuilt
      expect(loaded.built?(release)).to be(false)
      expect { loaded.artifact(release) }.to raise_error(/Prebuilt archive is missing/)
    end

    it 'rejects unsafe caller identities even when the manifest agrees' do
      package.build!(release)
      metadata = JSON.parse(File.read(manifest))
      ['../escape', '..\\escape'].each do |name|
        File.write(manifest, JSON.generate(metadata.merge('name' => name)))
        expect do
          load_prebuilt(name: name)
        end.to raise_error(ArgumentError, /Unsafe artifact filename/)
      end
    end

    it 'retains the caller content audit' do
      package.build!(release)
      audit = RubyGemRelease::Package::ContentAudit.new(expected_files: ['version.rb', 'README.md'])
      loaded = load_prebuilt(audit: audit)
      expect { loaded.artifact(release) }.to raise_error(/missing.*README.md/)
    end
  end

  context 'with source-aware content auditing' do
    let(:audit) { RubyGemRelease::Package::ContentAudit.new(expected_files: -> { ['version.rb'] }, root: directory) }
    let(:package) { described_class.new(gemspec: 'fixture.gemspec', directory: artifacts, audit: audit) }

    before do
      commands = [%w[init --quiet], %w[add version.rb], ['-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', 'commit', '--quiet', '-m', 'Initial']]
      commands.each do |arguments|
        output, error, status = Open3.capture3('git', *arguments)
        raise "#{output}\n#{error}" unless status.success?
      end
    end

    it 'checks built and reopened archives against the exact Git bytes' do
      path = package.build!(release)
      expect(audit.verify!(path)).to eq(path)
      reopened = described_class.new(gemspec: 'fixture.gemspec', directory: artifacts, audit: audit)
      expect(reopened.artifact(release)).to eq(path)
      File.write('version.rb', "VERSION = '1.2.3' # changed\n")
      expect { package.build!(release) }.to raise_error(/bytes differ from Git source: version.rb/)
    end

    it 'rejects accidentally shipped developer files and missing required files' do
      path = package.build!(release)
      missing = RubyGemRelease::Package::ContentAudit.new(expected_files: ['version.rb', 'README.md'])
      expect { missing.verify!(path) }.to raise_error(/missing.*README.md/)
      File.write('developer.txt', 'private notes')
      File.write('fixture.gemspec', File.read('fixture.gemspec').sub("['version.rb']", "['version.rb', 'developer.txt']"))
      expect { package.build!(release) }.to raise_error(/unexpected.*developer.txt/)
    end

    it 'requires generated files to be explicitly expected and exempts only their source bytes' do
      path = package.build!(release)
      File.write('generated.bin', "\x00\xFF".b)
      File.write('fixture.gemspec', File.read('fixture.gemspec').sub("['version.rb']", "['version.rb', 'generated.bin']"))
      generated = RubyGemRelease::Package::ContentAudit.new(expected_files: ['version.rb', 'generated.bin'], generated: ['generated.bin'])
      allowed = described_class.new(gemspec: 'fixture.gemspec', directory: artifacts, audit: generated)
      expect { allowed.build!(release) }.not_to raise_error
      expect { generated.verify!(path) }.not_to raise_error
      invalid = RubyGemRelease::Package::ContentAudit.new(expected_files: ['version.rb'], generated: ['generated.bin'])
      expect { invalid.verify!(path) }.to raise_error(/Generated paths must be included/)
    end

    it 'rejects unsafe or duplicate expectations and unavailable source commits' do
      ['../version.rb', '/version.rb', '', "bad\nname"].each do |unsafe|
        invalid = RubyGemRelease::Package::ContentAudit.new(expected_files: [unsafe])
        expect { invalid.verify!(package.build!(release)) }.to raise_error(ArgumentError, /Unsafe file path/)
      end
      duplicate = RubyGemRelease::Package::ContentAudit.new(expected_files: ['version.rb'] * 2)
      expect { duplicate.verify!(package.build!(release)) }.to raise_error(ArgumentError, /Duplicate/)
      unavailable = RubyGemRelease::Package::ContentAudit.new(expected_files: ['version.rb'], source: 'not-a-commit')
      expect { unavailable.verify!(package.build!(release)) }.to raise_error(/Cannot verify Git source/)
    end
  end
end
