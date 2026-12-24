# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/assets'
require 'ruby-gem-release/sbom'
require 'ruby-gem-release/release'
require 'tmpdir'

RSpec.describe RubyGemRelease::Assets do
  let(:root) { Dir.mktmpdir('assets-root-') }
  let(:data) { Dir.mktmpdir('assets-data-') }
  let(:release) { RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: Date.new(2026, 12, 18)) }
  let(:check) { [Gem.ruby, '-e', 'File.write(File.join(ARGV[0], "..", "checked"), ARGV.join(" ") + " " + ENV.values_at("RGR_ASSET_DIRECTORY", "RGR_RELEASE_VERSION", "RGR_RELEASE_COMMIT").join(" "))', '{artifact-directory}', '{release-version}', '{release-commit}'] }
  let(:package) { [Gem.ruby, '-e', 'Dir.mkdir("dist") unless Dir.exist?("dist"); File.write("dist/tool.tar.gz", "tool"); File.write("dist/SHA256SUMS", "sums")'] }

  def git(*)
    output, error, status = Open3.capture3('git', *, chdir: root)
    raise error unless status.success?

    output.strip
  end

  def assets(**options)
    described_class.new(files: ['dist/*'], package_command: package, artifact_check_command: check, root: root, directory: data, **options)
  end

  def retained(name)
    File.join(data, 'release-assets', name)
  end

  before do
    git('init', '--quiet', '-b', 'master')
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.com')
    File.write(File.join(root, '.gitignore'), "/dist/\n")
    git('add', '.')
    git('commit', '--quiet', '-m', 'Initial')
  end

  after { [root, data].each { |directory| FileUtils.remove_entry(directory) } }

  it 'builds, retains, inventories, and checks the retained copies with placeholders and environment', :aggregate_failures do
    commit = git('rev-parse', 'HEAD')
    paths = assets.build!(release, name: 'example', reserved: ['example-1.2.3.gem'])
    expect(paths.map { |path| File.basename(path) }).to eq(%w[SHA256SUMS tool.tar.gz example-1.2.3.assets.json])
    expect(File.binread(retained('tool.tar.gz'))).to eq('tool')
    inventory = JSON.parse(File.read(retained('example-1.2.3.assets.json')))
    expect(inventory).to eq('name' => 'example', 'version' => '1.2.3', 'commit' => commit, 'assets' => [
                              { 'name' => 'SHA256SUMS', 'size' => 4, 'sha256' => Digest::SHA256.hexdigest('sums') },
                              { 'name' => 'tool.tar.gz', 'size' => 4, 'sha256' => Digest::SHA256.hexdigest('tool') }
                            ])
    directory = File.join(data, 'release-assets')
    expect(File.read(File.join(data, 'checked'))).to eq("#{directory} 1.2.3 #{commit} #{directory} 1.2.3 #{commit}")
    expect(assets.artifacts(release)).to eq(paths)
  end

  describe 'with an SBOM' do
    let(:package) { [Gem.ruby, '-e', 'Dir.mkdir("dist") unless Dir.exist?("dist"); File.write("dist/tool.tar.gz", "tool"); File.write("dist/sbom.json", ARGV[0])', document] }

    def document = '{"spdxVersion":"SPDX-2.3","SPDXID":"SPDXRef-DOCUMENT"}'
    def sbom = RubyGemRelease::Sbom.new('dist/sbom.json', root: root, directory: data)

    it 'attaches it once, whether or not a glob also selects it, and lists it in the inventory', :aggregate_failures do
      { ['dist/*'] => %w[sbom.json tool.tar.gz], ['dist/*.tar.gz'] => %w[tool.tar.gz sbom.json] }.each do |globs, names|
        FileUtils.rm_rf(File.join(data, 'release-assets'))
        paths = assets(files: globs).build!(release, name: 'example', sbom: sbom)
        expect(paths.map { |path| File.basename(path) }).to eq(names + ['example-1.2.3.assets.json'])
        expect(JSON.parse(File.read(paths.last)).fetch('assets').map { |asset| asset['name'] }).to eq(names)
        expect(sbom.retained(paths)).to eq(retained('sbom.json'))
      end
    end

    it 'reuses the retained copy after the project wrote another SBOM' do
      assets.build!(release, name: 'example', sbom: sbom)
      File.write(File.join(root, 'dist', 'sbom.json'), 'the next version')
      expect(File.read(sbom.retained(assets.build!(release, name: 'example', sbom: sbom)))).to eq(document)
    end

    it 'retains nothing when the SBOM is not valid or shares its name with another asset', :aggregate_failures do
      package[-1] = '{}'
      expect { assets.build!(release, name: 'example', sbom: sbom) }.to raise_error(%r{The SBOM dist/sbom.json must be SPDX 2 JSON})
      package[-1] = document
      other = RubyGemRelease::Sbom.new('dist/other/tool.tar.gz', root: root, directory: data)
      FileUtils.mkdir_p(File.join(root, 'dist', 'other'))
      File.write(File.join(root, 'dist', 'other', 'tool.tar.gz'), document)
      expect { assets.build!(release, name: 'example', sbom: other) }.to raise_error(/distinct file names: tool.tar.gz/)
      expect(File).not_to exist(File.join(data, 'release-assets'))
    end
  end

  it 'reuses retained assets for the same release and commit without packaging again, but checks them again', :aggregate_failures do
    assets.build!(release, name: 'example')
    FileUtils.rm_rf(File.join(root, 'dist'))
    FileUtils.rm_f(File.join(data, 'checked'))
    failing_package = [Gem.ruby, '-e', 'abort "packaged again"']
    described_class.new(files: ['dist/*'], package_command: failing_package, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example')
    expect(File).to exist(File.join(data, 'checked'))
  end

  it 'detects retained files changed by the check command or afterwards', :aggregate_failures do
    mutating = [Gem.ruby, '-e', 'File.write(File.join(ARGV[0], "tool.tar.gz"), "changed")', '{artifact-directory}']
    expect { described_class.new(files: ['dist/*'], package_command: package, artifact_check_command: mutating, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(/Retained release asset changed: tool.tar.gz/)
    expect { assets.artifacts(release) }.to raise_error(/Retained release asset changed/)
  end

  it 'refuses retained assets from another commit or product' do
    assets.build!(release, name: 'example')
    File.write(File.join(root, 'README'), 'next')
    git('add', '.')
    git('commit', '--quiet', '-m', 'Advance')
    expect { assets.build!(release, name: 'example') }.to raise_error(/were built from .*remove .* to rebuild/)
    git('reset', '--quiet', '--hard', 'HEAD~1')
    expect { assets.build!(release, name: 'other') }.to raise_error(/belong to example, not other/)
  end

  it 'refuses a nonempty retained directory without an inventory' do
    FileUtils.mkdir_p(File.join(data, 'release-assets'))
    File.write(retained('stale'), 'x')
    expect { assets.build!(release, name: 'example') }.to raise_error(/not empty and has no inventory; remove it/)
    File.delete(retained('stale'))
    expect(assets.build!(release, name: 'example').size).to eq(3)
  end

  it 'reports failing commands with their output' do
    failing = [Gem.ruby, '-e', 'warn "no tools"; exit 3']
    expect { described_class.new(files: ['dist/*'], package_command: failing, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(/package_command failed \(3\)/)
    expect { described_class.new(files: ['dist/*'], package_command: package, artifact_check_command: failing, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(/artifact_check_command failed \(3\)/)
  end

  it 'rejects commands that leave source changes' do
    dirty = [Gem.ruby, '-e', 'File.write("tracked.txt", "x"); Dir.mkdir("dist"); File.write("dist/a", "a")']
    expect { described_class.new(files: ['dist/*'], package_command: dirty, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(/package_command changed the working tree.*tracked.txt/m)
  end

  it 'requires every pattern to match a regular file and rejects symbolic links', :aggregate_failures do
    expect { described_class.new(files: ['dist/*', 'missing/*'], package_command: package, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(ArgumentError, %r{matches no regular file: missing/\*})
    FileUtils.rm_rf([File.join(root, 'dist'), File.join(data, 'release-assets')])
    linking = [Gem.ruby, '-e', 'Dir.mkdir("dist"); File.write("outside", "x"); File.symlink(File.expand_path("outside"), "dist/link")']
    File.write(File.join(root, '.gitignore'), "/dist/\n/outside\n")
    git('commit', '--quiet', '-am', 'Ignore')
    expect { described_class.new(files: ['dist/*'], package_command: linking, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(%r{not a symbolic link: dist/link})
  end

  it 'rejects files reached through a symbolic link directory' do
    linking = [Gem.ruby, '-e', 'Dir.mkdir("real"); File.write("real/a", "a"); File.symlink("real", "dist")']
    File.write(File.join(root, '.gitignore'), "/dist\n/real/\n")
    git('commit', '--quiet', '-am', 'Ignore')
    expect { described_class.new(files: ['dist/*'], package_command: linking, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(/without symbolic links/)
  end

  it 'rejects duplicate basenames and collisions with release file names', :aggregate_failures do
    nested = [Gem.ruby, '-e', 'require "fileutils"; FileUtils.mkdir_p(%w[dist/a dist/b]); File.write("dist/a/tool", "a"); File.write("dist/b/tool", "b")']
    expect { described_class.new(files: ['dist/**/*'], package_command: nested, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example') }
      .to raise_error(/distinct file names: tool/)
    FileUtils.rm_rf(File.join(root, 'dist'))
    %w[release.bundle example-1.2.3.gem example-1.2.3.assets.json].each do |name|
      colliding = [Gem.ruby, '-e', "Dir.mkdir('dist') unless Dir.exist?('dist'); File.write('dist/#{name}', 'x')"]
      expect { described_class.new(files: ['dist/*'], package_command: colliding, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example', reserved: ['example-1.2.3.gem']) }
        .to raise_error(/collide with release file names: #{Regexp.escape(name)}/)
      FileUtils.rm_rf(File.join(root, 'dist'))
    end
  end

  it 'rejects names that GitHub would change or that gh reads as labels, leaving no partial copy', :aggregate_failures do
    ['tool#1.zip', 'my tool.zip', 'outil-é.zip', '.hidden', '-flag'].each do |name|
      named = [Gem.ruby, '-e', 'Dir.mkdir("dist") unless Dir.exist?("dist"); File.write(File.join("dist", ARGV[0]), "x")', '--', name]
      expect { described_class.new(files: ['dist/{*,.*}'], package_command: named, artifact_check_command: check, root: root, directory: data).build!(release, name: 'example') }
        .to raise_error(/names must use only letters/)
      FileUtils.rm_rf(File.join(root, 'dist'))
    end
    expect(Dir.children(data)).to be_empty
  end

  it 'validates configuration at construction', :aggregate_failures do
    [nil, [], ['/abs/*'], ['../up/*'], ['a/../b'], ['./dist/*'], ['dist//a'], ['dist/'], [''], ["a\nb"], [1]].each do |files|
      expect { described_class.new(files: files, package_command: package, artifact_check_command: check) }.to raise_error(ArgumentError, /files must/)
    end
    [nil, [], [''], 'make', [1]].each do |command|
      expect { described_class.new(files: ['dist/*'], artifact_check_command: command) }.to raise_error(ArgumentError, /artifact_check_command must/)
    end
    expect { described_class.new(files: ['dist/*'], package_command: [], artifact_check_command: check) }.to raise_error(ArgumentError, /package_command must/)
    expect(described_class.new(files: ['dist/*'], artifact_check_command: check).package_command).to be_nil
  end

  it 'rejects invalid or tampered inventories', :aggregate_failures do
    assets.build!(release, name: 'example')
    path = retained('example-1.2.3.assets.json')
    inventory = JSON.parse(File.read(path))
    [inventory.merge('version' => '1.2.4'), inventory.merge('extra' => 1), inventory.merge('assets' => []),
     inventory.merge('commit' => 'abc'), inventory.merge('assets' => [{ 'name' => '../x', 'size' => 1, 'sha256' => 'a' * 64 }]),
     inventory.merge('assets' => [inventory['assets'][0], inventory['assets'][0]])].each do |tampered|
      File.write(path, JSON.generate(tampered))
      expect { assets.artifacts(release) }.to raise_error(/inventory (is invalid|has duplicate names)/)
    end
    FileUtils.cp(path, retained('other-1.2.3.assets.json'))
    expect { assets.artifacts(release) }.to raise_error(/Expected one retained release asset inventory for 1.2.3, found 2/)
  end
end
