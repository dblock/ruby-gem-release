# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/downloads'
require 'ruby-gem-release/rspec'
require 'tmpdir'

RSpec.describe RubyGemRelease::Downloads do
  let(:root) { Dir.mktmpdir('downloads-root-') }
  let(:data) { Dir.mktmpdir('downloads-data-') }
  let(:zip) { RubyGemRelease::Download::Zip }
  let(:environment) { { 'GITHUB_RUN_ID' => '7', 'GITHUB_RUN_ATTEMPT' => '1' } }
  let(:source) { {} }

  def git(*)
    output, error, status = Open3.capture3('git', *, chdir: root)
    raise error unless status.success?

    output.strip
  end

  def downloads(*entries)
    described_class.new(entries, fetcher: RubyGemRelease::RSpec::DownloadSource.new(**source, directory: data), root: root, directory: data, environment: environment)
  end

  def requests
    RubyGemRelease::RSpec::DownloadSource.new(directory: data).requests
  end

  def artifact(**)
    RubyGemRelease::Download::Artifact.new(**)
  end

  def release_asset(**)
    RubyGemRelease::Download::ReleaseAsset.new(**)
  end

  def url(**)
    RubyGemRelease::Download::Url.new(**)
  end

  def read(path)
    File.binread(File.join(root, path))
  end

  before do
    git('init', '--quiet', '-b', 'master')
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.com')
    git('config', 'maintenance.auto', 'false')
    File.write(File.join(root, '.gitignore'), "/pkg/\n/tmp/\n")
    git('add', '.')
    git('commit', '--quiet', '-m', 'Initial')
  end

  after { FileUtils.rm_rf([root, data]) }

  it 'extracts every matching artifact except recovery artifacts, downloads release assets and pinned URLs, and records them', :aggregate_failures do
    source[:artifacts] = {
      'gems-x86_64-linux' => zip.write('example-1.2.3-x86_64-linux.gem' => 'linux', 'nested/' => '', 'nested/notes.txt' => 'notes'),
      'gems-java' => zip.write_deflated('example-1.2.3-java.gem' => 'java'),
      'release-gem-1.2.3-7-1' => zip.write('release.gem' => 'recovery'),
      'dry-run-release-gem-1.2.3-7-1' => zip.write('release.gem' => 'dry run'),
      'other' => zip.write('x' => 'x')
    }
    source[:releases] = { 'v1.2.0' => { 'example-1.2.0.tar.gz' => 'old', 'example-1.2.0.zip' => 'zip' } }
    source[:urls] = { 'https://example.com/signer.tar.gz' => 'signer' }
    paths = downloads(
      artifact(name: '*', into: 'pkg/native'),
      release_asset(tag: 'v1.2.0', name: '*.tar.gz', into: 'tmp/previous'),
      url(url: 'https://example.com/signer.tar.gz', sha256: Digest::SHA256.hexdigest('signer'), into: 'tmp/tools')
    ).fetch!
    expect(paths).to contain_exactly('pkg/native/example-1.2.3-x86_64-linux.gem', 'pkg/native/nested/notes.txt', 'pkg/native/example-1.2.3-java.gem',
                                     'pkg/native/x', 'tmp/previous/example-1.2.0.tar.gz', 'tmp/tools/signer.tar.gz')
    expect(read('pkg/native/example-1.2.3-java.gem')).to eq('java')
    expect(read('tmp/previous/example-1.2.0.tar.gz')).to eq('old')
    expect(File).not_to exist(File.join(root, 'pkg/native/release.gem'))
    expect(File).not_to exist(File.join(root, 'tmp/previous/example-1.2.0.zip'))
    record = JSON.parse(File.read(File.join(data, 'release-downloads.json')))
    expect(record.values_at('commit', 'attempt')).to eq([git('rev-parse', 'HEAD'), '7-1'])
  end

  it 'reuses the files of the same attempt and commit without fetching again' do
    source[:urls] = { 'https://example.com/a' => 'a' }
    list = [url(url: 'https://example.com/a', sha256: Digest::SHA256.hexdigest('a'), into: 'tmp/a')]
    expect(downloads(*list).fetch!).to eq(['tmp/a/a'])
    expect(downloads(*list).fetch!).to eq(['tmp/a/a'])
    expect(requests.size).to eq(1)
  end

  it 'refuses to reuse files of another attempt or commit, or changed files', :aggregate_failures do
    source[:urls] = { 'https://example.com/a' => 'a' }
    list = [url(url: 'https://example.com/a', sha256: Digest::SHA256.hexdigest('a'), into: 'tmp/a')]
    downloads(*list).fetch!
    environment['GITHUB_RUN_ATTEMPT'] = '2'
    expect { downloads(*list).fetch! }.to raise_error(/another commit or attempt; remove/)
    environment['GITHUB_RUN_ATTEMPT'] = '1'
    File.write(File.join(root, 'tmp/a/a'), 'changed')
    expect { downloads(*list).fetch! }.to raise_error(%r{Downloaded file changed: tmp/a/a})
  end

  it 'checks every directory before fetching anything', :aggregate_failures do
    source[:urls] = { 'https://example.com/a' => 'a' }
    first = url(url: 'https://example.com/a', sha256: Digest::SHA256.hexdigest('a'), into: 'tmp/a')
    FileUtils.mkdir_p(File.join(root, 'tmp/full'))
    File.write(File.join(root, 'tmp/full/old'), 'x')
    expect { downloads(first, artifact(name: 'a', into: 'tmp/full')).fetch! }.to raise_error(%r{tmp/full must be empty or absent; remove it to retry a failed download})
    expect { downloads(first, artifact(name: 'a', into: 'src')).fetch! }.to raise_error(/src must be ignored by Git/)
    File.write(File.join(root, 'tmp/file'), 'x')
    expect { downloads(first, artifact(name: 'a', into: 'tmp/file/x')).fetch! }.to raise_error(%r{tmp/file/x must not pass through a file or link})
    File.symlink(File.join(root, 'tmp/full'), File.join(root, 'tmp/link'))
    expect { downloads(first, artifact(name: 'a', into: 'tmp/link')).fetch! }.to raise_error(/must not pass through a file or link/)
    expect(requests).to be_empty
    expect(File).not_to exist(File.join(root, 'tmp/a'))
  end

  it 'accepts an existing empty directory and directory-only ignore patterns before the directory exists' do
    FileUtils.mkdir_p(File.join(root, 'tmp/empty'))
    source[:urls] = { 'https://example.com/a' => 'a' }
    expect(downloads(url(url: 'https://example.com/a', sha256: Digest::SHA256.hexdigest('a'), into: 'tmp/empty')).fetch!).to eq(['tmp/empty/a'])
  end

  it 'rejects collisions instead of overwriting and bounds the total size', :aggregate_failures do
    source[:artifacts] = { 'one' => zip.write('tool' => 'one'), 'two' => zip.write('tool' => 'two') }
    expect { downloads(artifact(name: '*', into: 'pkg')).fetch! }.to raise_error(%r{Downloads collide at pkg/tool})
    expect(read('pkg/tool')).to eq('one')
    source[:artifacts] = { 'dir' => zip.write('tool' => 'x', 'tool/' => '') }
    expect { downloads(artifact(name: 'dir', into: 'tmp/dir')).fetch! }.to raise_error(%r{Downloads collide at tmp/dir/tool})
    stub_const('RubyGemRelease::Downloads::TOTAL_LIMIT', 3)
    source[:urls] = { 'https://example.com/a' => 'abcd' }
    expect { downloads(url(url: 'https://example.com/a', sha256: Digest::SHA256.hexdigest('abcd'), into: 'tmp/big')).fetch! }.to raise_error(/total download limit/)
  end

  it 'rejects unsafe ZIP entries, links, and malformed archives', :aggregate_failures do
    {
      '../escape' => /unsafe file path/, '/absolute' => /unsafe file path/, 'a/../../b' => /unsafe file path/,
      'a\\b' => /unsafe file path/, 'C:/x' => /unsafe file path/, 'sub/.git/config' => /unsafe file path/
    }.each do |name, message|
      source[:artifacts] = { 'bad' => zip.write(name => 'x') }
      expect { downloads(artifact(name: 'bad', into: 'pkg/bad')).fetch! }.to raise_error(message)
    end
    source[:artifacts] = { 'link' => zip.write('link' => ['/etc/passwd', 0o120777]) }
    expect { downloads(artifact(name: 'link', into: 'pkg/link')).fetch! }.to raise_error(/isn't a regular file: link/)
    source[:artifacts] = { 'broken' => 'not a zip' }
    expect { downloads(artifact(name: 'broken', into: 'pkg/broken')).fetch! }.to raise_error(/broken is not a valid ZIP/)
    expect(File).not_to exist(File.join(root, '../escape'))
  end

  it 'requires matches and a matching URL digest, and rejects unsafe release asset names', :aggregate_failures do
    source[:artifacts] = { 'other' => zip.write('x' => 'x') }
    expect { downloads(artifact(name: 'gems-*', into: 'pkg/a')).fetch! }.to raise_error(/No artifact of this run matches gems-\*/)
    source[:releases] = { 'v1' => { 'a.zip' => 'a', '../b' => 'b' } }
    expect { downloads(release_asset(tag: 'v1', name: '*.tar.gz', into: 'pkg/b')).fetch! }.to raise_error(/No asset of release v1 matches \*.tar.gz/)
    expect { downloads(release_asset(tag: 'v1', name: '../b', into: 'pkg/c')).fetch! }.to raise_error(/unsafe name/)
    expect { downloads(release_asset(tag: 'v2', name: 'a.zip', into: 'pkg/e')).fetch! }.to raise_error(/no published release v2/)
    expect { downloads(url(url: 'https://example.com/b', sha256: 'b' * 64, into: 'pkg/f')).fetch! }.to raise_error(/HTTP 404/)
    source[:urls] = { 'https://example.com/a' => 'tampered' }
    expect { downloads(url(url: 'https://example.com/a', sha256: Digest::SHA256.hexdigest('a'), into: 'pkg/d')).fetch! }.to raise_error(/different SHA-256/)
    expect(File).not_to exist(File.join(root, 'pkg/d/a'))
  end

  it 'validates its entries' do
    [nil, [], ['pkg'], [artifact(name: 'a', into: 'pkg'), 'x']].each do |entries|
      expect { described_class.new(entries) }.to raise_error(ArgumentError, /nonempty array of RubyGemRelease::Download/)
    end
  end

  describe RubyGemRelease::Download::Zip do
    it 'round-trips stored and deflated entries and verifies sizes and checksums', :aggregate_failures do
      [false, true].each do |deflate|
        entries = []
        described_class.each_entry(described_class.public_send(deflate ? :write_deflated : :write, { 'a' => 'x' * 1000, 'd/' => '' }), limit: 2000) { |item| entries << item }
        expect(entries.map { |item| [item.name, item.directory, item.data.bytesize] }).to eq([['a', false, 1000], ['d/', true, 0]])
      end
      bytes = described_class.write('a' => 'hello')
      expect { described_class.each_entry(bytes.sub('hello', 'jello'), limit: 100) { nil } }.to raise_error(ArgumentError, /CRC-32/)
      expect { described_class.each_entry(described_class.write('a' => 'x' * 200), limit: 100) { nil } }.to raise_error(ArgumentError, /download limit/)
      expect { described_class.each_entry(bytes[0, 20], limit: 100) { nil } }.to raise_error(ArgumentError, /not a ZIP/)
    end

    it 'rejects encrypted, unsupported, and inflating-beyond-size entries', :aggregate_failures do
      bytes = described_class.write('a' => 'hello').b
      central = bytes.index("PK\x01\x02".b)
      encrypted = bytes.dup.tap { |copy| copy[central + 8, 2] = [1].pack('v') }
      expect { described_class.each_entry(encrypted, limit: 100) { nil } }.to raise_error(ArgumentError, /encrypted/)
      method = bytes.dup.tap { |copy| copy[central + 10, 2] = [12].pack('v') }
      expect { described_class.each_entry(method, limit: 100) { nil } }.to raise_error(ArgumentError, /method 12/)
      deflated = described_class.write_deflated('a' => 'x' * 1000).b
      central = deflated.index("PK\x01\x02".b)
      small = deflated.dup.tap { |copy| copy[central + 24, 4] = [10].pack('V') }
      expect { described_class.each_entry(small, limit: 2000) { nil } }.to raise_error(ArgumentError, /expands beyond its size/)
      corrupt = described_class.write('a' => 'not deflate data').b
      corrupt[corrupt.index("PK\x01\x02".b) + 10, 2] = [8].pack('v')
      expect { described_class.each_entry(corrupt, limit: 100) { nil } }.to raise_error(ArgumentError, /not valid deflate data/)
    end
  end
end
