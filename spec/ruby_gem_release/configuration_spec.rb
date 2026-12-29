# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'tmpdir'
require 'ruby-gem-release/configuration'

RSpec.describe RubyGemRelease::Configuration do
  around do |example|
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        FileUtils.mkdir_p('lib/example')
        File.write('lib/example/version.rb', "module Example\n  VERSION = '1.2.3'\nend\n")
        example.run
      end
    end
  end

  let(:keywords) { [] }

  before do
    [RubyGemRelease::Workflow::RubyGem, RubyGemRelease::Workflow::SemanticRubyGem].each do |type|
      allow(type).to receive(:new) { |**options| keywords.push([type, options]) && :workflow }
    end
  end

  def configure(settings, **)
    File.write('rgr.json', JSON.generate(settings))
    described_class.new.workflow(**)
    keywords.last.last
  end

  def changelog(content)
    File.write('CHANGELOG.md', content)
    configure({})[:changelog]
  end

  it 'works without a file, discovering the version file and skipping a missing changelog', :aggregate_failures do
    expect(described_class.new.workflow).to eq(:workflow)
    type, options = keywords.last
    expect(type).to eq(RubyGemRelease::Workflow::RubyGem)
    expect(options.keys).to eq(%i[version changelog])
    expect(options[:version].read).to eq('1.2.3')
    expect(options[:changelog]).to be_nil
  end

  it 'detects the changelog format from pending and released headings', :aggregate_failures do
    expect(changelog("## [Unreleased]\n")).to be_a(RubyGemRelease::Changelog::KeepAChangelog)
    expect(changelog("## [1.2.3] - 2026-01-02\n")).to be_a(RubyGemRelease::Changelog::KeepAChangelog)
    expect(changelog("### 1.2.4 (Next)\n")).to be_a(RubyGemRelease::Changelog::Intridea)
    expect(changelog("### 1.2.3 (2026/01/02)\n")).to be_a(RubyGemRelease::Changelog::Intridea)
    expect { changelog("# Changes\n") }.to raise_error(ArgumentError, /set changelog-format/)
    expect { changelog("## [Unreleased]\n## 1.0.0 (2026/01/02)\n") }.to raise_error(ArgumentError, /set changelog-format/)
  end

  it 'takes an explicit changelog format', :aggregate_failures do
    File.write('CHANGES.md', "### 1.2.4 (Next)\n")
    expect(configure({ 'changelog-format' => 'disabled' })[:changelog]).to be_nil
    expect(configure({ 'changelog-format' => 'github-release-notes' })[:changelog]).to be_a(RubyGemRelease::Changelog::GitHubReleaseNotes)
    expect(configure({ 'changelog-format' => 'intridea', 'changelog' => 'CHANGES.md' })[:changelog]).to be_a(RubyGemRelease::Changelog::Intridea)
    expect { configure({ 'changelog-format' => 'other' }) }.to raise_error(ArgumentError, /changelog-format must be/)
    expect { configure({ 'changelog' => 'MISSING.md' }) }.to raise_error(ArgumentError, /MISSING.md does not exist/)
    expect { configure({ 'changelog-format' => 'intridea' }) }.to raise_error(ArgumentError, /CHANGELOG.md does not exist/)
    expect { configure({ 'changelog-format' => 'github-release-notes', 'placeholder' => 'x' }) }.to raise_error(ArgumentError, /does not accept placeholder/)
    expect(configure({ 'changelog-format' => 'github-release-notes', 'changelog' => 'CHANGES.md' })[:changelog]).to be_a(RubyGemRelease::Changelog::GitHubReleaseNotes)
  end

  it 'maps branch-updates to its keyword and refuses other values', :aggregate_failures do
    expect(configure({ 'branch-updates' => 'none' })).to include(branch_updates: :none)
    expect(configure({ 'branch-updates' => 'push' })).to include(branch_updates: :push)
    expect(configure({ 'branch-updates' => 'pull-request' })).to include(branch_updates: :pull_request)
    expect { configure({ 'branch-updates' => false }) }.to raise_error(/branch-updates must be "push" or "pull-request" or "none"/)
  end

  it 'maps tag-updates to its keyword and refuses other values', :aggregate_failures do
    expect(configure({ 'branch-updates' => 'none', 'tag-updates' => 'none' })).to include(branch_updates: :none, tag_updates: :none)
    expect(configure({ 'tag-updates' => 'commit' })).to include(tag_updates: :commit)
    expect { configure({ 'tag-updates' => 'push' }) }.to raise_error(/tag-updates must be "commit" or "none"/)
  end

  it 'maps the settings to workflow keywords', :aggregate_failures do
    options = configure({ 'version-file' => 'lib/example/version.rb', 'next-version' => 'disabled', 'destinations' => ['github'],
                          'channels' => { 'next' => {}, 'beta' => { 'destinations' => %w[rubygems github], 'keep' => 2 } },
                          'branches' => ['1.x'], 'floating-tags' => ['major'], 'sbom' => 'pkg/example.spdx.json',
                          'version-references' => [{ 'file' => 'README.md', 'pattern' => '@v(?<version>[\d.]+)' }],
                          'release-references' => [{ 'file' => 'docs/*.md', 'pattern' => 'v(?<version>\d+)' }] })
    expect(options).to include(next_version: nil, destinations: [:github], branches: ['1.x'], floating_tags: ['major'], sbom: 'pkg/example.spdx.json')
    expect(options[:channels].transform_values(&:destinations)).to eq('next' => [:github], 'beta' => %i[rubygems github])
    expect(options[:channels]['beta'].keep).to eq(2)
    expect(options[:version_references]).to eq('README.md' => [/@v(?<version>[\d.]+)/])
    expect(options[:release_references]).to eq('docs/*.md' => [/v(?<version>\d+)/])
  end

  it 'takes an SBOM path or the format of a generated SBOM', :aggregate_failures do
    expect(configure({ 'sbom' => { 'generate' => 'cyclonedx' } })[:sbom]).to eq(generate: :cyclonedx)
    expect(configure({ 'sbom' => { 'include' => ['*.cdx.json'], 'generate' => 'cyclonedx' } })[:sbom]).to eq(generate: :cyclonedx, include: ['*.cdx.json'])
    [true, '', {}, { 'generate' => true }, { 'generate' => 'spdx' }, { 'generate' => 'cyclonedx', 'all' => true }, { 'include' => ['a'] },
     { 'generate' => 'cyclonedx', 'include' => 'a' }, { 'generate' => 'cyclonedx', 'include' => [1] }].each do |value|
      expect { configure({ 'sbom' => value }) }
        .to raise_error(ArgumentError, 'rgr.json: sbom must be a path, such as "pkg/example.spdx.json", or { "generate": "cyclonedx" }, which can have an "include" list of paths.')
    end
  end

  it 'lets keywords replace settings without building them', :aggregate_failures do
    FileUtils.rm('lib/example/version.rb')
    options = configure({ 'next-version' => 'minor' }, version: :object, changelog: nil, next_version: :major)
    expect(options).to eq(version: :object, changelog: nil, next_version: :major)
  end

  it 'leaves the semantic workflow its own changelog and next version' do
    options = configure({ 'workflow' => 'semantic' })
    expect([keywords.last.first, options.keys]).to eq([RubyGemRelease::Workflow::SemanticRubyGem, [:version]])
  end

  it 'generates the notes of a semantic release at any changelog path', :aggregate_failures do
    expect(configure({ 'workflow' => 'semantic', 'changelog' => 'HISTORY.md' })[:changelog]).to be_a(RubyGemRelease::Changelog::Generated)
    expect(configure({ 'workflow' => 'semantic', 'changelog-format' => 'disabled' })[:changelog]).to be_nil
    expect { configure({ 'workflow' => 'semantic', 'changelog-format' => 'intridea' }) }.to raise_error(ArgumentError, /semantic release must be/)
    expect { configure({ 'workflow' => 'semantic', 'placeholder' => 'x' }) }.to raise_error(ArgumentError, /does not accept placeholder/)
  end

  it 'rejects values that are not strings or files that do not exist', :aggregate_failures do
    expect { configure({ 'changelog' => nil }) }.to raise_error(ArgumentError, /changelog must be a nonempty string/)
    expect { configure({ 'version-file' => 5 }) }.to raise_error(ArgumentError, /version-file must be a nonempty string/)
    expect { configure({ 'version-file' => 'nope.rb' }) }.to raise_error(ArgumentError, /version-file nope.rb does not exist/)
    expect { described_class.new('lib') }.to raise_error(ArgumentError, 'lib: the file cannot be read.')
  end

  it 'rejects bad files and values', :aggregate_failures do
    { { 'other' => 1 } => /unknown settings other/, { 'workflow' => 'reviewed' } => /workflow must be/,
      { 'next-version' => '2.0.0' } => /next-version must be/, { 'destinations' => ['npm'] } => /destinations must be/,
      { 'channels' => ['next'] } => /channels must map/, { 'version-references' => { 'README.md' => 'x' } } => /must be a list/,
      { 'release-references' => [{ 'file' => 'README.md', 'pattern' => '(' }] } => /invalid pattern/ }.each do |settings, message|
      expect { configure(settings) }.to raise_error(ArgumentError, message)
    end
    File.write('rgr.json', '[')
    expect { described_class.new }.to raise_error(ArgumentError, /rgr.json: the file is not valid JSON/)
    File.write('rgr.json', '[]')
    expect { described_class.new }.to raise_error(ArgumentError, /must hold a JSON object/)
    expect { described_class.new('missing.json') }.to raise_error(ArgumentError, 'missing.json: the file does not exist.')
  end

  it 'asks for version-file when lib holds no or several version files', :aggregate_failures do
    FileUtils.mkdir_p('lib/other')
    File.write('lib/other/version.rb', '')
    expect { configure({}) }.to raise_error(ArgumentError, /set version-file, since lib holds lib.*and lib/)
    FileUtils.rm_r('lib')
    expect { configure({}) }.to raise_error(ArgumentError, /no version.rb/)
  end

  it 'builds a real workflow that installs tasks' do
    %i[RubyGem SemanticRubyGem].each { |name| allow(RubyGemRelease::Workflow.const_get(name)).to receive(:new).and_call_original }
    File.write('example.gemspec', "Gem::Specification.new { |s| s.name = 'example'; s.version = '1.2.3'; s.summary = 'x'; s.authors = ['x'] }\n")
    File.write('CHANGELOG.md', "## [Unreleased]\n")
    File.write('rgr.json', JSON.generate('destinations' => ['github'], 'next-version' => 'minor'))
    expect(described_class.new.workflow.publication).to eq([:github])
  end
end
