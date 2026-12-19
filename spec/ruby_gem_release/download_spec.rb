# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/download'

RSpec.describe RubyGemRelease::Download do
  let(:sha256) { 'A' * 64 }

  it 'accepts one source per entry with normalized values', :aggregate_failures do
    artifact = described_class.new(artifact: 'gems-*', into: 'pkg/native/')
    expect([artifact.source, artifact.artifact, artifact.into]).to eq([:artifact, 'gems-*', 'pkg/native'])
    release = described_class.new(release: 'v1.2.0', asset: '*.tar.gz', into: 'tmp/previous')
    expect([release.source, release.release, release.asset]).to eq([:release, 'v1.2.0', '*.tar.gz'])
    url = described_class.new(url: 'https://example.com/tools/signer-2.1.tar.gz?x=1', sha256: sha256, into: 'tmp/tools')
    expect([url.source, url.name, url.sha256]).to eq([:url, 'signer-2.1.tar.gz', 'a' * 64])
    expect(described_class.new(url: 'https://example.com/download', sha256: sha256, name: 'tool.zip', into: 'tmp').name).to eq('tool.zip')
    expect(artifact).to be_frozen
  end

  it 'requires exactly one source and only the fields of that source', :aggregate_failures do
    [{}, { artifact: 'a', release: 'v1', asset: 'x' }, { artifact: 'a', url: 'https://example.com/a', sha256: sha256 }].each do |fields|
      expect { described_class.new(into: 'tmp', **fields) }.to raise_error(ArgumentError, /exactly one of artifact:, release:, or url:/)
    end
    expect { described_class.new(artifact: 'a', asset: 'x', into: 'tmp') }.to raise_error(ArgumentError, /only artifact: and into:/)
    expect { described_class.new(artifact: 'a', sha256: sha256, into: 'tmp') }.to raise_error(ArgumentError, /only artifact: and into:/)
    expect { described_class.new(release: 'v1', asset: 'x', name: 'n', into: 'tmp') }.to raise_error(ArgumentError, /only release:, asset:, and into:/)
    expect { described_class.new(release: 'v1', into: 'tmp') }.to raise_error(ArgumentError, /requires asset:/)
    expect { described_class.new(url: 'https://example.com/a', sha256: sha256, asset: 'x', into: 'tmp') }.to raise_error(ArgumentError, /only url:, sha256:, name:, and into:/)
  end

  it 'rejects unusable patterns, tags, URLs, digests, and names', :aggregate_failures do
    ['', "a\nb", 1].each do |pattern|
      expect { described_class.new(artifact: pattern, into: 'tmp') }.to raise_error(ArgumentError, /artifact: must be a nonempty name or glob/)
      expect { described_class.new(release: 'v1', asset: pattern, into: 'tmp') }.to raise_error(ArgumentError, /asset: must be/)
    end
    ['', '.', '..', "v1\n", 1].each { |tag| expect { described_class.new(release: tag, asset: 'a', into: 'tmp') }.to raise_error(ArgumentError, /must be a tag/) }
    ['http://example.com/a', 'https://user:secret@example.com/a', 'https://example.com/a#part', 'https:///a', 'not a url', 'ftp://example.com/a', 1].each do |url|
      expect { described_class.new(url: url, sha256: sha256, into: 'tmp') }.to raise_error(ArgumentError, /HTTPS URL without credentials/)
    end
    [nil, 'a' * 63, 'g' * 64].each do |digest|
      expect { described_class.new(url: 'https://example.com/a', sha256: digest, into: 'tmp') }.to raise_error(ArgumentError, /64-digit hexadecimal sha256:/)
    end
    expect { described_class.new(url: 'https://example.com/', sha256: sha256, into: 'tmp') }.to raise_error(ArgumentError, /needs a file name/)
    ['..', '.git', 'a/b', 'a:b', "a\tb"].each do |name|
      expect { described_class.new(url: 'https://example.com/a', sha256: sha256, name: name, into: 'tmp') }.to raise_error(ArgumentError, /needs a file name/)
    end
  end

  it 'requires a repository-relative into directory outside .git', :aggregate_failures do
    [nil, '', '/tmp/x', '../x', 'a/../b', './a', '.git/x', 'a/.GIT', 'a//b', "a\nb", 'a\\b'].each do |into|
      expect { described_class.new(artifact: 'a', into: into) }.to raise_error(ArgumentError, /repository-relative directory outside .git/)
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
