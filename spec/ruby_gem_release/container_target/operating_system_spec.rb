# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/container_target/archive'
require 'ruby-gem-release/container_target/operating_system'
require_relative '../../fixtures/image_archive'

RSpec.describe RubyGemRelease::ContainerTarget::OperatingSystem do
  let(:alpine) { "NAME=\"Alpine Linux\"\nID=alpine\nVERSION_ID=3.25.1\n" }
  let(:debian) { "ID=debian\nVERSION_ID=\"13\"\n" }
  let(:musl) { "C:Q1abc=\nP:musl\nV:1.2.6-r2\nA:x86_64\nL:MIT\no:musl\nF:lib\nR:ld-musl-x86_64.so.1\n\n" }
  let(:ssl) { "P:libssl3\nV:3.5.4-r0\nA:x86_64\nL:Apache-2.0\no:openssl\n\n" }

  def read_image(*layers, **)
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'widget.tar')
      File.binwrite(path, ImageArchive.docker('amd64', *layers, **))
      RubyGemRelease::ContainerTarget::Archive.read(path)
    end
  end

  def read(*layers)
    described_class.read(read_image(*layers.map { |files| ImageArchive.layer(files) }), 'widget.tar')
  end

  def names(*layers)
    read(*layers).packages.map(&:name)
  end

  def refuse(reason)
    raise_error(RubyGemRelease::ContainerTarget::Error, "widget.tar: the operating system packages of the image cannot be listed, because #{reason}. Set sbom to the path of an SBOM that your project builds.")
  end

  it 'finds no operating system in an image from scratch' do
    expect(read({ 'widget' => 'program' })).to be_nil
  end

  it 'reads the source and license of Alpine packages', :aggregate_failures do
    system = read({ 'etc/os-release' => { link: '../usr/lib/os-release' }, 'usr/lib/os-release' => alpine, 'lib/apk/db/installed' => musl + ssl })
    expect(system).to have_attributes(id: 'alpine', version: '3.25.1')
    expect(system.packages.map(&:to_h)).to eq(
      [{ type: 'apk', name: 'musl', version: '1.2.6-r2', architecture: 'x86_64', source: nil, license: 'MIT' },
       { type: 'apk', name: 'libssl3', version: '3.5.4-r0', architecture: 'x86_64', source: 'openssl', license: 'Apache-2.0' }]
    )
  end

  it 'reads a database below usr, and a system without a version' do
    system = read({ 'etc/os-release' => "ID=wolfi\n", 'lib' => { link: 'usr/lib' }, './usr/lib/apk/db/installed' => musl })
    expect(system).to have_attributes(id: 'wolfi', version: nil, packages: [have_attributes(name: 'musl')])
  end

  it 'uses the os-release file in etc before the one in usr' do
    base = { 'usr/lib/os-release' => alpine, 'etc/os-release' => { link: '/usr/lib/os-release' }, 'lib/apk/db/installed' => musl }
    expect(read(base, { 'etc/os-release' => "ID=derived\nVERSION_ID=\"\"\n" })).to have_attributes(id: 'derived', version: nil)
  end

  it 'leaves out removed Debian packages' do
    status = <<~STATUS
      Package: libc6
      Status: install ok installed
      Architecture: amd64
      Source: glibc (2.41-12)
      Version: 2.41-12+deb13u1
      Description: GNU C Library
       Version: not a field

      Package: gone
      Status: deinstall ok config-files
      Architecture: amd64
      Version: 1

      Package: held
      Status: hold ok installed
      Architecture: all
      Source: other
      Version: 1:2.0
    STATUS
    packages = read({ 'usr/lib/os-release' => debian, 'var/lib/dpkg/status' => status }).packages
    expect(packages.map { |package| package.to_h.values_at(:type, :name, :version, :source) }).to eq([%w[deb libc6 2.41-12+deb13u1 glibc@2.41-12], %w[deb held 1:2.0 other]])
  end

  it 'reads the package files of an image without a package manager' do
    base = { 'usr/lib/os-release' => debian, 'var/lib/dpkg/status.d/base-files' => "Package: base-files\nVersion: 13\nArchitecture: amd64\n", 'var/lib/dpkg/status.d/base-files.md5sums' => "0  etc/passwd\n" }
    expect(names(base, { 'var/lib/dpkg/status.d/tzdata' => "Package: tzdata\nVersion: 2026c-0\nArchitecture: all\n" })).to eq(%w[base-files tzdata])
  end

  describe 'with several layers' do
    let(:base) { { 'usr/lib/os-release' => alpine, 'lib/apk/db/installed' => musl } }

    it 'uses the files of the last one', :aggregate_failures do
      expect(names(base, { 'lib/apk/db' => :directory, 'lib/apk/db/installed' => musl + ssl })).to eq(%w[musl libssl3])
      # An opaque directory hides earlier layers, and keeps the files of its own layer before and after it.
      expect(names(base, { 'lib/apk/db/installed' => ssl, 'lib/apk/.wh..wh..opq' => '' })).to eq(%w[libssl3])
      # A link that replaces a directory hides the files in it.
      expect(names(base, { 'lib' => { link: 'usr/lib' }, 'usr/lib/apk/db/installed' => ssl })).to eq(%w[libssl3])
    end

    it 'follows linked directories, so that one database has one path', :aggregate_failures do
      linked = { 'usr/lib/os-release' => alpine, 'lib' => { link: 'usr/lib' }, 'usr/lib/apk/db/installed' => musl }
      expect(names(linked, { 'lib/apk/db/installed' => ssl })).to eq(%w[libssl3])
      expect { read(linked, { 'lib/apk/db/.wh.installed' => '' }) }.to refuse('it is based on alpine and has no apk or dpkg packages')
      expect(names(linked, { 'lib' => :directory, 'lib/apk/db/installed' => ssl })).to eq(%w[libssl3 musl])
      expect(names(linked, { '.wh.lib' => '', 'lib/apk/db/installed' => ssl })).to eq(%w[libssl3 musl])
    end

    it 'leaves out what a later layer removes', :aggregate_failures do
      %w[lib/apk/db/.wh.installed .wh.lib lib/.wh..wh..opq].each do |removed|
        expect { read(base, { removed => '' }) }.to refuse('it is based on alpine and has no apk or dpkg packages')
      end
      expect(read(base, { '.wh..wh..opq' => '' })).to be_nil
    end
  end

  %w[var/lib/rpm/Packages usr/lib/sysimage/rpm/rpmdb.sqlite var/lib/pacman/local/zlib-1.3-1/desc].each do |database|
    it "refuses #{database}, unless it is empty or removed", :aggregate_failures do
      mixed = { 'usr/lib/os-release' => alpine, 'lib/apk/db/installed' => musl, database => 'packages' }
      # Old systems have no `os-release` file.
      [{ database => 'packages' }, { database => :link }, mixed].each { |layer| expect { read(layer) }.to refuse("the library cannot read #{database}") }
      expect(read({ database => '' })).to be_nil
      [database, File.join(File.dirname(database), ".wh.#{File.basename(database)}")].each { |later| expect(names(mixed, { later => '' })).to eq(%w[musl]) }
    end
  end

  it 'refuses a system that it cannot identify or list', :aggregate_failures do
    expect { read({ 'etc/os-release' => "ID=\"fedora\"\n" }) }.to refuse('it is based on fedora and has no apk or dpkg packages')
    expect { read({ 'lib/apk/db/installed' => musl }) }.to refuse('it has no readable os-release file')
    expect { read({ 'etc/os-release' => :link }) }.to refuse('it has no readable os-release file')
    expect { read({ 'etc/os-release' => "NAME=x\n" }) }.to refuse('its os-release file has no ID')
    expect { read({ 'etc/os-release' => alpine, 'lib/apk/db/installed' => :link }) }.to refuse('lib/apk/db/installed is a link')
    expect { read({ 'etc/os-release' => alpine, 'lib/apk/db/installed' => "P:musl\nA:x86_64\n" }) }.to refuse('a package in lib/apk/db/installed has no V field')
    expect { read({ 'etc/os-release' => debian, 'var/lib/dpkg/status' => "Package: libc6\nVersion: 1\n" }) }.to refuse('a package in var/lib/dpkg/status has no Architecture field')
  end

  it 'refuses a database whose directory links to an unknown place', :aggregate_failures do
    system = { 'etc/os-release' => debian, 'var/lib/dpkg/status' => "Package: libc6\nVersion: 1\nArchitecture: amd64\n" }
    expect { read(system.merge('var/lib/dpkg/status.d' => { link: '/opt/status.d' })) }.to refuse('var/lib/dpkg/status.d is a link')
    expect { read(system.merge('var/lib/rpm' => { link: '/opt/rpm' })) }.to refuse('var/lib/rpm is a link')
    expect(names(system.merge('var/lib/rpm' => { link: '../../usr/lib/sysimage/rpm' }))).to eq(%w[libc6])
    expect { read({ 'var/lib/dpkg' => { link: '/opt/dpkg' } }) }.to refuse('it has no readable os-release file')
    # Links in a circle lead nowhere.
    expect(read({ 'widget' => 'program', 'lib' => { link: 'lib64' }, 'var' => { link: 'var' } })).to be_nil
  end

  it 'reads empty files, and refuses damaged ones', :aggregate_failures do
    base = { 'usr/lib/os-release' => debian, 'var/lib/dpkg/status' => '', 'var/lib/dpkg/status.d/a' => "Package: a\nVersion: 1\nArchitecture: all\n" }
    expect(names(base)).to eq(%w[a])
    expect { read(base, { 'var/lib/dpkg/status.d/b' => 'cut off' }) }.to refuse('var/lib/dpkg/status.d/b is damaged')
    expect { read(base, { 'etc/os-release' => '' }) }.to refuse('its os-release file has no ID')
  end

  it 'reads the long names of tar records', :aggregate_failures do
    base = { 'usr/lib/os-release' => alpine, 'lib/apk/db/installed' => musl }
    { 'x' => "29 path=lib/apk/db/installed\n", 'L' => "lib/apk/db/installed\0" }.each do |type, name|
      later = ImageArchive.layer({ 'record' => name, 'short' => ssl })
      later = ImageArchive.retype(later, type)
      image = read_image(ImageArchive.layer(base), later)
      expect(described_class.read(image, 'widget.tar').packages.map(&:name)).to eq(%w[libssl3])
    end
  end

  it 'limits the files that it holds, whatever a layer compresses to', :aggregate_failures do
    files = ->(image, **limits) { RubyGemRelease::ContainerTarget::SystemFiles.read(image, 'widget.tar', **limits) }
    layers = %w[a b].map { |name| ImageArchive.layer({ "var/lib/dpkg/status.d/#{name}" => 'x' * 100, 'widget' => 'program' * 100 }) }
    image = read_image(*layers)
    expect(files.call(image, file_limit: 100, total_limit: 200).size).to eq(2)
    expect { files.call(image, file_limit: 99) }
      .to raise_error(RubyGemRelease::ContainerTarget::Error, 'widget.tar: var/lib/dpkg/status.d/a in an image layer holds more than 99 bytes.')
    expect { files.call(image, total_limit: 199) }
      .to raise_error(RubyGemRelease::ContainerTarget::Error, 'widget.tar: the operating system files in the image layers hold more than 199 bytes.')
  end

  it 'refuses a Windows image and a damaged layer', :aggregate_failures do
    image = read_image(ImageArchive.layer({ 'widget' => 'program' }))
    windows = image.with(platform: image.platform.merge('os' => 'windows'))
    expect { described_class.read(windows, 'widget.tar') }.to refuse('it is a windows image')
    cut = ImageArchive.layer({ 'widget' => 'program' * 100 }).byteslice(0, 1024)
    ['not a tar', cut].each { |layer| expect { described_class.read(read_image(layer), 'widget.tar') }.to raise_error(RubyGemRelease::ContainerTarget::Error, 'widget.tar: an image layer is damaged.') }
  end
end
