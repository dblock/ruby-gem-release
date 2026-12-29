# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/generated_sbom'
require 'ruby-gem-release/release'
require 'ruby-gem-release/container_target'
require 'rubygems/package'
require 'tmpdir'
require_relative '../fixtures/image_archive'

RSpec.describe RubyGemRelease::GeneratedSbom do
  let(:directory) { File.realpath(Dir.mktmpdir('generated-sbom-')) }
  let(:release) { RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: Date.new(2026, 12, 18)) }
  let(:rexml) { Gem::Specification.find_by_name('rexml').version }
  # The gems were locked at a development version, with tool for two platforms, and checker only for tests.
  let(:lockfile) do
    <<~LOCK
      PATH
        remote: .
        specs:
          core (0.0.1)
            tool
          widget (0.0.1)
            bundler
            core
            leaf (~> 1)
            rexml

      GEM
        remote: https://rubygems.org/
        specs:
          checker (3.0.0)
            leaf
          leaf (1.4.0)
          rexml (#{rexml})
          tool (2.0.0)
            portable
          tool (2.0.0-java)
            jar (>= 1)
          jar (1.0.0-java)
          portable (0.9.0)

      PLATFORMS
        java
        ruby

      DEPENDENCIES
        checker
        core!
        widget!

      BUNDLED WITH
        2.6.1
    LOCK
  end
  let!(:epoch) { ENV.fetch('SOURCE_DATE_EPOCH', nil) }

  before { ENV['SOURCE_DATE_EPOCH'] = '86400' }

  after do
    ENV['SOURCE_DATE_EPOCH'] = epoch
    FileUtils.remove_entry(directory)
  end

  def project(name = 'project', lock: lockfile, file: 'Gemfile.lock')
    File.join(directory, name).tap do |root|
      FileUtils.mkdir_p(root)
      File.write(File.join(root, file), lock) if lock
    end
  end

  # Builds a gem at the release version, outside the project.
  def gem(name, *dependencies)
    spec = Gem::Specification.new(name, '1.2.3') do |gem|
      gem.authors = ['Fixture']
      gem.summary = 'SBOM fixture.'
      gem.license = 'MIT'
      gem.homepage = 'https://example.com'
      dependencies.each { |dependency| gem.add_dependency(*dependency) }
      gem.add_development_dependency('checker', '>= 0')
    end
    Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Dir.chdir(directory) { File.join(directory, Gem::Package.build(spec)) } }
  end

  def widget
    gem('widget', 'bundler', 'core', ['leaf', '~> 1'], 'rexml')
  end

  def generate(*paths, root: project)
    described_class::CycloneDX.new(paths, root: root).generate
  end

  def document(...)
    JSON.parse(generate(...))
  end

  def components(document)
    document.fetch('components').map { |component| component.fetch('purl') }
  end

  it 'describes the built gem and the locked gems that it needs at run time', :aggregate_failures do
    document = document(gem('widget', ['leaf', '~> 1'], 'rexml', 'tool'))
    expect(document).to include('bomFormat' => 'CycloneDX', 'specVersion' => '1.7', 'version' => 1)
    expect(document['metadata']['timestamp']).to eq('1970-01-02T00:00:00Z')
    expect(document['metadata']['component']).to eq(
      'type' => 'library', 'bom-ref' => 'pkg:gem/widget@1.2.3', 'name' => 'widget', 'version' => '1.2.3', 'purl' => 'pkg:gem/widget@1.2.3', 'licenses' => [{ 'license' => { 'id' => 'MIT' } }]
    )
    expect(components(document)).to eq(['pkg:gem/jar@1.0.0', 'pkg:gem/leaf@1.4.0', 'pkg:gem/portable@0.9.0', "pkg:gem/rexml@#{rexml}", 'pkg:gem/tool@2.0.0'])
    expect(document['dependencies'].to_h(&:values)).to eq(
      'pkg:gem/widget@1.2.3' => ['pkg:gem/leaf@1.4.0', "pkg:gem/rexml@#{rexml}", 'pkg:gem/tool@2.0.0'], 'pkg:gem/tool@2.0.0' => ['pkg:gem/jar@1.0.0', 'pkg:gem/portable@0.9.0'],
      'pkg:gem/jar@1.0.0' => [], 'pkg:gem/leaf@1.4.0' => [], 'pkg:gem/portable@0.9.0' => [], "pkg:gem/rexml@#{rexml}" => []
    )
  end

  it 'lists no licenses of dependencies, so that the bytes do not depend on which gems are installed' do
    expect(document(gem('widget', 'leaf', 'rexml'))['components'].filter_map { |component| component['licenses'] }).to eq([])
  end

  it 'leaves out gems for tests, and unreleased gems of the repository with what only they need' do
    expect(components(document(gem('widget', 'leaf')))).to eq(['pkg:gem/leaf@1.4.0'])
  end

  it 'describes a gem without dependencies', :aggregate_failures do
    document = document(gem('widget'))
    expect(document['components']).to eq([])
    expect(document['dependencies']).to eq([{ 'ref' => 'pkg:gem/widget@1.2.3', 'dependsOn' => [] }])
  end

  it 'lists Bundler at the version that wrote the lockfile' do
    expect(components(document(gem('widget', 'bundler')))).to eq(['pkg:gem/bundler@2.6.1'])
  end

  it 'gives the same bytes in another directory at another time, without local paths', :aggregate_failures do
    path = gem('widget', 'leaf', 'tool')
    first = generate(path, root: project('first'))
    allow(Time).to receive(:now).and_return(Time.at(0))
    expect(generate(path, root: project('second'))).to eq(first)
    expect(first).not_to include(directory)
    expect(first).to end_with("}\n")
  end

  it 'numbers the document from its content', :aggregate_failures do
    path = gem('widget', 'leaf')
    first = document(path)
    expect(first['serialNumber']).to match(/\Aurn:uuid:\h{8}-\h{4}-8\h{3}-[89ab]\h{3}-\h{12}\z/)
    digest = Digest::SHA256.hexdigest(JSON.generate(first.except('serialNumber')))
    expect(first['serialNumber'].delete('-')).to start_with("urn:uuid:#{digest[0, 12]}8#{digest[13, 3]}")
    ENV['SOURCE_DATE_EPOCH'] = '86401'
    expect(document(path)['serialNumber']).not_to eq(first['serialNumber'])
  end

  it 'uses the time of the gem build without a source commit time' do
    ENV.delete('SOURCE_DATE_EPOCH')
    expect(document(gem('widget'))['metadata']['timestamp']).to eq('1980-01-02T00:00:00Z')
  end

  it 'describes gems released together in one SBOM that starts from the first', :aggregate_failures do
    paths = [widget, gem('core', 'tool')]
    document = document(*paths)
    expect(document['metadata']['component']['purl']).to eq('pkg:gem/widget@1.2.3')
    expect(components(document)).to include('pkg:gem/core@1.2.3', 'pkg:gem/tool@2.0.0').and(satisfy { |purls| purls.none?(/0\.0\.1|widget/) })
    expect(document['dependencies'].find { |entry| entry['ref'] == 'pkg:gem/widget@1.2.3' }['dependsOn']).to include('pkg:gem/core@1.2.3')
    reversed = document(*paths.reverse)
    expect(reversed['metadata']['component']['purl']).to eq('pkg:gem/core@1.2.3')
    expect(components(reversed)).to include('pkg:gem/widget@1.2.3')
  end

  it 'keeps the credentials of private sources and Git remotes out of the document and the messages', :aggregate_failures do
    lock = <<~LOCK
      GIT
        remote: https://user:s3cret@git.example.com/org/forked.git?token=s3cret
        revision: 0123456789012345678901234567890123456789
        specs:
          forked (0.1.0)
            hidden

      GEM
        remote: https://user:s3cret@gems.example.com/private/?access_token=s3cret
        specs:
          hidden (2.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        forked!
        hidden!
    LOCK
    root = project(lock: lock)
    document = generate(gem('widget', 'forked'), root: root)
    expect(components(JSON.parse(document))).to eq(['pkg:gem/forked@0.1.0', 'pkg:gem/hidden@2.0.0'])
    expect(document).not_to match(/s3cret|user|token|example\.com/)
    [gem('widget', 'other'), gem('widget', ['hidden', '>= 3'])].each do |path|
      expect { generate(path, root: root) }.to raise_error(satisfy { |error| !error.message.match?(/s3cret|example\.com/) })
    end
  end

  it 'stops without a lockfile, and with one that does not fit the gem', :aggregate_failures do
    hint = 'Run bundle install, or set sbom to the path of an SBOM that your project builds.'
    expect { generate(widget, root: project(lock: nil)) }.to raise_error("The generated SBOM takes its versions from Gemfile.lock, which is missing. #{hint}")
    expect { generate(gem('widget', 'other')) }.to raise_error("Gemfile.lock does not list other, which the released gems need. #{hint}")
    expect { generate(gem('widget', ['leaf', '>= 2'])) }.to raise_error("Gemfile.lock lists leaf 1.4.0, but the released gems need >= 2. #{hint}")
  end

  it 'reads gems.locked, and the lockfile of the Gemfile that Bundler uses in the repository', :aggregate_failures do
    path = gem('widget', 'leaf')
    root = project(file: 'gems.locked')
    expect(components(document(path, root: root))).to eq(['pkg:gem/leaf@1.4.0'])
    FileUtils.mkdir_p(File.join(root, 'gemfiles'))
    bundled = File.join(root, 'gemfiles', 'release.gemfile.lock')
    File.write(bundled, lockfile.gsub('1.4.0', '1.5.0'))
    allow(Bundler).to receive(:default_lockfile).and_return(Pathname.new(bundled))
    expect(components(document(path, root: root))).to eq(['pkg:gem/leaf@1.5.0'])
    allow(Bundler).to receive(:default_lockfile).and_raise(Bundler::GemfileNotFound)
    expect(components(document(path, root: root))).to eq(['pkg:gem/leaf@1.4.0'])
  end

  it 'stops when the generator does not load' do
    generator = described_class::CycloneDX.new([widget], root: project)
    allow(generator).to receive(:require).with('bundler/sbom/version').and_raise(LoadError, 'cannot load such file')
    expect { generator.generate }.to raise_error('The generated SBOM needs the bundler-sbom gem, which did not load: cannot load such file. Run bundle install.')
  end

  it 'accepts only a known format and no other key', :aggregate_failures do
    ['cyclonedx', :cyclonedx].each { |format| expect(described_class.new({ generate: format }).name).to eq('sbom.cdx.json') }
    [{}, { generate: nil }, { generate: true }, { generate: :spdx }, { generate: :cyclonedx, all: true }, { 'generate' => 'cyclonedx' }, { generate: :cyclonedx, include: 'a' }].each do |settings|
      expect { described_class.new(settings) }
        .to raise_error(ArgumentError, "sbom must be a path, such as 'pkg/example.spdx.json', or { generate: :cyclonedx }, which can have an include: list of paths.")
    end
  end

  describe '#build!' do
    def root = File.join(directory, 'project')
    def data = File.join(directory, 'data')

    def build(path)
      described_class.new({ generate: :cyclonedx }, root: root, directory: data).describe([path]).build!(release, name: 'widget')
    end

    before do
      project
      Open3.capture3('git', 'init', '--quiet', chdir: root)
      Open3.capture3('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', '-c', 'commit.gpgsign=false', 'commit', '--quiet', '--allow-empty', '-m', 'Commit', chdir: root)
    end

    it 'retains the document once and leaves the repository unchanged', :aggregate_failures do
      files = Dir.glob('**/*', base: root)
      path = gem('widget', 'leaf')
      retained = build(path)
      expect(retained).to eq([File.join(data, 'release-assets', 'sbom.cdx.json')])
      expect(File.read(retained.first)).to eq(generate(path, root: root))
      expect(Dir.glob('**/*', base: root)).to eq(files)
      File.delete(File.join(root, 'Gemfile.lock'))
      expect(build(path)).to eq(retained)
    end

    # A CycloneDX file of the project as a tool writes it at one time.
    def write_included(path, time)
      package = { type: 'library', 'bom-ref': 'left@1', name: 'left', purl: 'pkg:npm/left@1', evidence: { occurrences: [{ location: time }] } }
      File.write(File.join(root, path), JSON.generate(
                                          bomFormat: 'CycloneDX', specVersion: '1.6', serialNumber: "urn:uuid:#{time}", annotations: [{ timestamp: time }],
                                          metadata: { timestamp: time, component: { type: 'application', 'bom-ref': 'portal', name: 'portal' } }, components: [package],
                                          dependencies: [{ ref: 'portal', dependsOn: ['left@1'] }]
                                        ))
    end

    def include_files(*entries)
      FileUtils.rm_rf(data)
      sbom = described_class.new({ generate: :cyclonedx, include: entries }, root: root, directory: data)
      File.read(sbom.describe([gem('widget', 'leaf')]).build!(release, name: 'widget').first)
    end

    it 'includes files of the project, with the same bytes when a tool writes them again', :aggregate_failures do
      write_included('portal.cdx.json', 'monday')
      first = include_files('*.cdx.json')
      write_included('portal.cdx.json', 'tuesday')
      expect(include_files('*.cdx.json', 'portal.cdx.json')).to eq(first)
      document = JSON.parse(first)
      expect(document['components'].map { |component| component['bom-ref'] }).to eq(%w[pkg:gem/leaf@1.4.0 portal.cdx.json#portal portal.cdx.json#left@1])
      expect(document['dependencies'].to_h(&:values)).to include('pkg:gem/widget@1.2.3' => %w[pkg:gem/leaf@1.4.0 portal.cdx.json#portal], 'portal.cdx.json#portal' => ['portal.cdx.json#left@1'])
      expect(first).not_to include('monday')
    end

    it 'checks the included paths before the release starts, and the files when it generates the document', :aggregate_failures do
      expect { described_class.new({ generate: :cyclonedx, include: ['../a.json'] }) }.to raise_error(ArgumentError, %r{\Asbom includes "\.\./a\.json", which is not a path or glob})
      expect(described_class.new({ generate: :cyclonedx, include: [] }).name).to eq('sbom.cdx.json')
      expect { include_files('*.cdx.json') }.to raise_error('sbom includes "*.cdx.json", which matches no file.')
      expect(Dir.exist?(data)).to be(false)
    end

    it 'explains a generated document that cannot be signed and a retained copy that is gone', :aggregate_failures do
      path = gem('widget')
      ['{}', '{'].each do |content|
        allow(described_class::CycloneDX).to receive(:new).and_return(instance_double(described_class::CycloneDX, generate: content))
        expect { build(path) }.to raise_error('The generated SBOM is not a CycloneDX document that can be signed. Instead, set sbom to the path of an SBOM that your project builds.')
      end
      allow(described_class::CycloneDX).to receive(:new).and_call_original
      File.delete(*build(path))
      expect { build(path) }.to raise_error(/\AThe SBOM sbom\.cdx\.json is missing\. Remove .* to retain it again\.\z/)
    end

    it 'retains nothing when the document cannot be generated or signed', :aggregate_failures do
      stub_const('RubyGemRelease::Sbom::LIMIT', 10)
      expect { build(widget) }.to raise_error('The generated SBOM is larger than 16 MiB, the most that can be signed. Instead, set sbom to the path of an SBOM that your project builds.')
      File.delete(File.join(root, 'Gemfile.lock'))
      expect { build(widget) }.to raise_error(/which is missing/)
      expect(Dir.exist?(data)).to be(false)
    end
  end

  describe 'with container images' do
    def status
      <<~STATUS
        Package: tzdata
        Architecture: all
        Version: 1:2026c-0+deb13u1

        Package: libc6
        Architecture: ARCH
        Source: glibc (2.41-12)
        Version: 2.41-12+b1
      STATUS
    end

    def zone = 'pkg:deb/debian/tzdata@1:2026c-0%2Bdeb13u1?arch=all&distro=debian-13'
    def musl = 'pkg:apk/wolfi/pqc-musl@1-r0?arch=x86_64&distro=wolfi'

    def image(repository, file, architecture, files)
      path = File.join(directory, file)
      File.binwrite(path, ImageArchive.docker(architecture, ImageArchive.layer(files)))
      [repository, file, RubyGemRelease::ContainerTarget::Archive.read(path)]
    end

    def debian(architecture)
      image('ghcr.io/example/widget', "widget-#{architecture}.tar", architecture,
            { 'etc/os-release' => "ID=debian\nVERSION_ID=\"13\"\n", 'var/lib/dpkg/status' => status.sub('ARCH', architecture) })
    end

    def wolfi
      image('docker.io/example/wolfi', 'wolfi.tar', 'amd64', { 'etc/os-release' => "ID=wolfi\n", 'usr/lib/apk/db/installed' => "P:PQC-musl\nV:1-r0\nA:x86_64\nL:MIT\n" })
    end

    def describe_images(*images)
      JSON.parse(described_class::CycloneDX.new([gem('widget', ['leaf', '~> 1'])], root: project, images: images).generate)
    end

    def purl((repository, _, image), architecture)
      "pkg:oci/#{repository.split('/').last}@#{image.manifest.digest}?arch=#{architecture}&repository_url=#{repository.gsub('/', '%2F')}"
    end

    def libc(architecture)
      "pkg:deb/debian/libc6@2.41-12%2Bb1?arch=#{architecture}&distro=debian-13&upstream=glibc%402.41-12"
    end

    it 'describes each image with the packages of its operating system, and lists a shared package once', :aggregate_failures do
      images = [debian('amd64'), debian('arm64'), image('docker.io/example/scratch', 'scratch.tar', 'amd64', { 'widget' => 'program' })]
      amd, arm, scratch = images.zip(%w[amd64 arm64 amd64]).map { |found, architecture| purl(found, architecture) }
      document = describe_images(*images)
      depends = document['dependencies'].to_h(&:values)
      expect(depends).to include(amd => ['os/debian-13', libc('amd64'), zone], arm => ['os/debian-13', libc('arm64'), zone], scratch => [], zone => [])
      expect(depends['pkg:gem/widget@1.2.3']).to eq(['pkg:gem/leaf@1.4.0', *[amd, arm, scratch].sort])
      references = document['components'].map { |component| component['bom-ref'] }
      expect(references).to contain_exactly('pkg:gem/leaf@1.4.0', amd, arm, scratch, 'os/debian-13', zone, libc('amd64'), libc('arm64'))
      expect(document['components']).to include(
        { 'type' => 'container', 'bom-ref' => arm, 'name' => 'ghcr.io/example/widget', 'version' => '1.2.3', 'description' => 'Container image for linux/arm64', 'purl' => arm }
      )
      expect(document['serialNumber']).not_to eq(describe_images['serialNumber'])
    end

    it 'describes a rolling release without a version, and packages with a license' do
      expect(describe_images(wolfi)['components']).to include(
        { 'type' => 'operating-system', 'bom-ref' => 'os/wolfi', 'name' => 'wolfi' },
        { 'type' => 'library', 'bom-ref' => musl, 'name' => 'PQC-musl', 'version' => '1-r0', 'purl' => musl, 'licenses' => [{ 'license' => { 'name' => 'MIT' } }] }
      )
    end

    it 'gives the images of a prerelease no package URL, because it pushes none', :aggregate_failures do
      found = image('ghcr.io/example/widget', 'widget.tar', 'amd64', { 'widget' => 'program' })
      images = described_class::ContainerImages.new([found], version: '1.2.4.pre.next.1')
      reference = "container/ghcr.io/example/widget@#{found.last.manifest.digest}"
      expect(images.references).to eq([reference])
      expect(images.components.map(&:keys)).to eq([%w[type bom-ref name version description]])
      expect(images.dependencies).to eq([{ 'ref' => reference, 'dependsOn' => [] }])
    end

    it 'lists an image file that two repositories take as an image of each' do
      _, file, read = wolfi
      document = describe_images(['ghcr.io/example/wolfi', file, read], ['docker.io/example/wolfi', file, read])
      expect(document['components'].select { |component| component['type'] == 'container' }.map { |component| component['name'] }).to contain_exactly('ghcr.io/example/wolfi', 'docker.io/example/wolfi')
    end
  end

  it 'gives the released gems no package URL without a release to RubyGems', :aggregate_failures do
    gems = [gem('widget', 'core', ['leaf', '~> 1']), gem('core', 'tool')]
    document = JSON.parse(described_class::CycloneDX.new(gems, root: project, registry: false).generate)
    expect(document['metadata']['component']).to include('bom-ref' => 'widget@1.2.3').and(satisfy { |component| !component.key?('purl') })
    expect(document['components'].filter_map { |component| component['bom-ref'] unless component['purl'] }).to eq(['core@1.2.3'])
    expect(document['dependencies'].to_h(&:values)).to include('widget@1.2.3' => ['core@1.2.3', 'pkg:gem/leaf@1.4.0'], 'core@1.2.3' => ['pkg:gem/tool@2.0.0'])
  end
end
