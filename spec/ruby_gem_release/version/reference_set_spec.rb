# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'ruby-gem-release/version/reference_set'

RSpec.describe RubyGemRelease::Version::ReferenceSet do
  around do |example|
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) { example.run }
    end
  end

  before do
    File.write('README.md', "gem 'example', '1.0.0'\nuses: owner/example@v1.0.0\n")
    FileUtils.mkdir_p('docs')
    File.write('docs/usage.md', "gem 'example', '1.0.0'\n")
    File.write('docs/other.md', "gem 'example', '1.0.0'\n")
  end

  let(:gem_line) { /gem 'example', '(?<version>[^']+)'/ }

  it 'sets every reference in literal files and globs to the version', :aggregate_failures do
    described_class.new({ 'README.md' => [gem_line, %r{owner/example@v(?<version>\d+\.\d+\.\d+)}], 'docs/*.md' => [gem_line] }, name: 'references').update!('1.2.3')
    expect(File.read('README.md')).to eq("gem 'example', '1.2.3'\nuses: owner/example@v1.2.3\n")
    expect(File.read('docs/usage.md')).to eq("gem 'example', '1.2.3'\n")
    expect(File.read('docs/other.md')).to eq("gem 'example', '1.2.3'\n")
  end

  it 'is idempotent and leaves unchanged files untouched', :aggregate_failures do
    references = described_class.new({ 'README.md' => [gem_line] }, name: 'references')
    references.update!('1.2.3')
    modified = File.mtime('README.md')
    allow(File).to receive(:write).and_call_original
    references.update!('1.2.3')
    expect(File).not_to have_received(:write)
    expect(File.mtime('README.md')).to eq(modified)
  end

  it 'fails before writing anything when a pattern matches nothing', :aggregate_failures do
    references = described_class.new({ 'README.md' => [gem_line], 'docs/usage.md' => [/version (?<version>\S+)/] }, name: 'release_references')
    expect { references.update!('1.2.3') }.to raise_error(ArgumentError, 'release_references pattern /version (?<version>\S+)/ matches nothing in docs/usage.md')
    expect(File.read('README.md')).to eq("gem 'example', '1.0.0'\nuses: owner/example@v1.0.0\n")
  end

  it 'fails when a glob matches no file or a literal file is missing', :aggregate_failures do
    expect { described_class.new({ 'missing/*.md' => [gem_line] }, name: 'references').update!('1.2.3') }.to raise_error(ArgumentError, 'references glob missing/*.md matches no file')
    expect { described_class.new({ 'MISSING.md' => [gem_line] }, name: 'references').update!('1.2.3') }.to raise_error(ArgumentError, 'references file MISSING.md does not exist')
  end

  it 'requires a match in every listed file, even for the same pattern', :aggregate_failures do
    File.write('docs/usage.md', "Install the gem.\n")
    references = described_class.new({ 'README.md' => [gem_line], 'docs/usage.md' => [gem_line] }, name: 'release_references')
    expect { references.update!('1.2.3') }.to raise_error(ArgumentError, %r{matches nothing in docs/usage.md})
    expect(File.read('README.md')).to include("'1.0.0'")
  end

  it 'needs a match in only one file of a glob' do
    File.write('docs/other.md', "Nothing here.\n")
    described_class.new({ 'docs/*.md' => [gem_line] }, name: 'references').update!('1.2.3')
    expect(File.read('docs/usage.md')).to eq("gem 'example', '1.2.3'\n")
  end

  it 'names the keyword of the failing pattern in a combined set' do
    first = described_class.new({ 'README.md' => [gem_line] }, name: 'version_references')
    second = described_class.new({ 'docs/usage.md' => [/missing (?<version>\S+)/] }, name: 'release_references')
    expect { (first + second).update!('1.2.3') }.to raise_error(ArgumentError, %r{\Arelease_references pattern .* matches nothing in docs/usage.md\z})
  end

  it 'fails when the version capture does not take part in a match' do
    references = described_class.new({ 'README.md' => [/gem 'example'(?:, '(?<version>9[^']*)')?/] }, name: 'references')
    expect { references.update!('1.2.3') }.to raise_error(ArgumentError, /matched without its version capture/)
  end

  context 'with a reference in a workflow file' do
    before do
      FileUtils.mkdir_p(%w[.git .github/workflows gems/example/.github/workflows])
      File.write('.github/workflows/release.yml', "uses: owner/example@v1.0.0\n")
      File.write('gems/example/.github/workflows/release.yml', "uses: owner/example@v1.0.0\n")
    end

    let(:references) { described_class.new({ 'README.md' => [gem_line], '.github/workflows/*.yml' => [%r{owner/example@v(?<version>[\d.]+)}] }, name: 'release_references') }

    it 'fails before writing anything, even when the file has the version already', :aggregate_failures do
      ['1.2.3', '1.0.0'].each do |version|
        expect { references.update!(version) }.to raise_error(ArgumentError, %r{\Arelease_references pattern .* matches in \.github/workflows/release\.yml, and the token of a workflow cannot push})
      end
      expect(File.read('README.md')).to include("'1.0.0'")
    end

    it 'accepts a file that has the version already in a tag-only release', :aggregate_failures do
      expect { references.update!('1.0.0', tag_only: true) }.not_to raise_error
      expect { references.update!('1.2.3', tag_only: true) }.to raise_error(ArgumentError, /cannot push/)
    end

    it 'accepts a workflow file that the pattern does not match' do
      references = described_class.new({ '{README.md,.github/workflows/*.yml}' => [gem_line] }, name: 'references')
      expect { references.update!('1.2.3') }.not_to raise_error
    end

    it 'updates a file that GitHub does not run, outside the root of the repository' do
      described_class.new({ 'gems/example/.github/workflows/release.yml' => [/@v(?<version>[\d.]+)/] }, name: 'references').update!('1.2.3')
      expect(File.read('gems/example/.github/workflows/release.yml')).to include('@v1.2.3')
    end

    it 'finds the root of the repository above the current directory' do
      Dir.chdir('gems/example') do
        references = described_class.new({ '../../.github/workflows/release.yml' => [/@v(?<version>[\d.]+)/] }, name: 'references')
        expect { references.update!('1.2.3') }.to raise_error(ArgumentError, /cannot push/)
      end
    end
  end

  it 'combines sets, applying patterns of the same file in order' do
    first = described_class.new({ 'README.md' => [gem_line] }, name: 'version_references')
    second = described_class.new({ 'README.md' => [%r{owner/example@v(?<version>\d+\.\d+\.\d+)}] }, name: 'release_references')
    (first + second).update!('2.0.0')
    expect(File.read('README.md')).to eq("gem 'example', '2.0.0'\nuses: owner/example@v2.0.0\n")
  end

  it 'rejects malformed references at construction', :aggregate_failures do
    [nil, {}, [], { 'README.md' => [] }, { 'README.md' => gem_line }, { 'README.md' => ['text'] }, { 'README.md' => [/(\d+)/] }, { README: [gem_line] }, { '' => [gem_line] }].each do |references|
      expect { described_class.new(references, name: 'version_references') }
        .to raise_error(ArgumentError, 'version_references must map file paths or globs to arrays of regular expressions with a named version capture')
    end
  end
end
