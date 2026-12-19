# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/downloads'

RSpec.describe RubyGemRelease::Download do
  let(:sha256) { 'A' * 64 }
  let(:artifact) { RubyGemRelease::Download::Artifact }
  let(:release_asset) { RubyGemRelease::Download::ReleaseAsset }
  let(:url) { RubyGemRelease::Download::URL }

  it 'has one subclass per source with normalized, frozen values', :aggregate_failures do
    entry = artifact.new(name: 'gems-*', into: 'pkg/native/')
    expect([entry.name, entry.into]).to eq(['gems-*', 'pkg/native'])
    expect(entry).to be_a(described_class).and be_frozen
    entry = release_asset.new(tag: 'v1.2.0', name: '*.tar.gz', into: 'tmp/previous')
    expect([entry.tag, entry.name, entry.into]).to eq(['v1.2.0', '*.tar.gz', 'tmp/previous'])
    entry = url.new(url: 'https://example.com/tools/signer-2.1.tar.gz?x=1', sha256: sha256, into: 'tmp/tools')
    expect([entry.name, entry.sha256]).to eq(['signer-2.1.tar.gz', 'a' * 64])
    expect(url.new(url: 'https://example.com/download', sha256: sha256, name: 'tool.zip', into: 'tmp').name).to eq('tool.zip')
  end

  it 'accepts only the keywords of each source', :aggregate_failures do
    expect { artifact.new(name: 'a', sha256: sha256, into: 'tmp') }.to raise_error(ArgumentError, /unknown keyword: :sha256/)
    expect { release_asset.new(tag: 'v1', name: 'x', sha256: sha256, into: 'tmp') }.to raise_error(ArgumentError, /unknown keyword: :sha256/)
    expect { release_asset.new(tag: 'v1', into: 'tmp') }.to raise_error(ArgumentError, /missing keyword: :name/)
    expect { url.new(url: 'https://example.com/a', into: 'tmp') }.to raise_error(ArgumentError, /missing keyword: :sha256/)
  end

  it 'rejects the base class and leaves downloading to subclasses', :aggregate_failures do
    expect { described_class.new(into: 'tmp') }.to raise_error(ArgumentError, /use a Download subclass/)
    expect { Class.new(described_class).new(into: 'tmp').download(nil, nil) }.to raise_error(NotImplementedError, /must implement download/)
  end

  it 'rejects unusable patterns, tags, URLs, digests, and names', :aggregate_failures do
    ['', "a\nb", 1].each do |pattern|
      expect { artifact.new(name: pattern, into: 'tmp') }.to raise_error(ArgumentError, /download name: must be a nonempty name or glob/)
      expect { release_asset.new(tag: 'v1', name: pattern, into: 'tmp') }.to raise_error(ArgumentError, /download name: must be/)
    end
    ['', '.', '..', "v1\n", 1].each { |tag| expect { release_asset.new(tag: tag, name: 'a', into: 'tmp') }.to raise_error(ArgumentError, /must be a tag/) }
    ['http://example.com/a', 'https://user:secret@example.com/a', 'https://example.com/a#part', 'https:///a', 'not a url', 'ftp://example.com/a', 1].each do |location|
      expect { url.new(url: location, sha256: sha256, into: 'tmp') }.to raise_error(ArgumentError, /HTTPS URL without credentials/)
    end
    [nil, 'a' * 63, 'g' * 64].each do |digest|
      expect { url.new(url: 'https://example.com/a', sha256: digest, into: 'tmp') }.to raise_error(ArgumentError, /download sha256: must be 64 hexadecimal digits/)
    end
    expect { url.new(url: 'https://example.com/', sha256: sha256, into: 'tmp') }.to raise_error(ArgumentError, /download name: must be a file name/)
    ['..', '.git', 'a/b', 'a:b', "a\tb"].each do |name|
      expect { url.new(url: 'https://example.com/a', sha256: sha256, name: name, into: 'tmp') }.to raise_error(ArgumentError, /download name: must be a file name/)
    end
  end

  it 'requires a repository-relative into directory outside .git', :aggregate_failures do
    [nil, '', '/tmp/x', '../x', 'a/../b', './a', '.git/x', 'a/.GIT', 'a//b', "a\nb", 'a\\b'].each do |into|
      expect { artifact.new(name: 'a', into: into) }.to raise_error(ArgumentError, /repository-relative directory outside .git/)
    end
  end

  it 'matches exact names without glob characters and globs with braces otherwise', :aggregate_failures do
    expect(described_class.match?('gems', 'gems')).to be(true)
    expect(described_class.match?('gems', 'gems-x')).to be(false)
    expect(described_class.match?('gems-*', 'gems-x86_64-linux')).to be(true)
    expect(described_class.match?('gems-{java,ruby}', 'gems-java')).to be(true)
    expect(described_class.match?('gem?', 'gems')).to be(true)
    expect(described_class.match?('[ab].zip', 'a.zip')).to be(true)
  end
end
