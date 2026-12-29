# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/generated_sbom'

RSpec.describe RubyGemRelease::GeneratedSbom::UrlCredentials do
  def remove(text, url: true)
    described_class.remove(text, url: url)
  end

  it 'removes the user and password of a URL, where only the characters themselves end them', :aggregate_failures do
    { 'https://user:secret@host/a' => 'https://host/a', 'https://token@host' => 'https://host', 'https://user:pa%2Fss@host/a' => 'https://host/a',
      'https://user:a%23b@host/x' => 'https://host/x', 'https://user:p%40a%2Fb@host/x' => 'https://host/x', 'https://user:p@ss@host/x' => 'https://host/x',
      'https://user:se&cret@host/a' => 'https://host/a', 'https://host%3Fq=a@b/c' => 'https://b/c', 'https:///user:pw@host/a' => 'https:///host/a',
      'https:/user:pw@host/a' => 'https:/host/a', 'https:\\\\user:pw@host/a' => 'https:\\\\host/a', 'https://user:pw@[::1]:8080/a' => 'https://[::1]:8080/a', 'git+ssh://git@github.com/a/b.git' => 'git+ssh://github.com/a/b.git',
      'https://user:pw@host/@scope/b' => 'https://host/@scope/b' }.each do |text, clean|
      expect([remove(text), remove(text, url: false)]).to eq([clean, clean]), text
    end
    expect(remove('https://us"er:12<w@host/x', url: false)).to eq('https://host/x')
    expect(remove('//user:pw@host/a')).to eq('//host/a')
    expect(remove('https://user:pa ss@host')).to eq('https://host')
  end

  it 'removes them from a URL that is encoded in a package URL or in another URL', :aggregate_failures do
    { 'pkg:npm/a@1.0.0?vcs_url=git%2Bhttps%3A%2F%2Fuser%3Apw%40host%2Fx&arch=x86' => 'pkg:npm/a@1.0.0?vcs_url=git%2Bhttps://host/x&arch=x86',
      'pkg:npm/a@1.0.0?vcs_url=git%2Bhttps%3A%2F%2Fuser%3Ap%2540a%252Fb%2523%40host%2Fx' => 'pkg:npm/a@1.0.0?vcs_url=git%2Bhttps://host/x',
      'pkg:npm/a@1.0.0?vcs_url=git+https://user:pw%40host/x.git#sub/@scope' => 'pkg:npm/a@1.0.0?vcs_url=git%2Bhttps://host/x.git#sub/@scope',
      'pkg:npm/a@1.0.0?arch=x86&vcs_url=git+https://user:se&cret@host/x' => 'pkg:npm/a@1.0.0?arch=x86&vcs_url=git%2Bhttps://host/x',
      'https://proxy/?u=https%3A%2F%2Fuser%3Apw%40host%2Fx&b=1' => 'https://proxy/?u=https://host/x&b=1',
      'https://proxy/?u=https%253A%252F%252Fuser%253Apw%2540host%252Fx' => 'https://proxy/?u=https://host/x',
      'https://proxy:8080/?u=https://user:pw@host/x' => 'https://proxy:8080/?u=https://host/x' }.each { |text, clean| expect(remove(text)).to eq(clean), text }
  end

  it 'keeps URLs without credentials', :aggregate_failures do
    ['https://host/a?b=c#d', 'https://host:8080/a', 'https://other/@scope/b', 'https://registry.example:4873/@scope/b/-/b-1.0.0.tgz', 'https://example.com/me@example.com', 'me@example.com',
     'https://[::1]/a?x=me@example.com', 'https://host:/a', "https://localhost:5000/v2/a@sha256:#{'9f' * 32}", 'https://host:8080/a@v1.2.3', 'file:///Users/me@x/a', 'a@1.0.0', 'https://host/ünï',
     'pkg:deb/x@1?repository_url=https://host&upstream=glibc%402.36', 'pkg:npm/%40scope/a@1.0.0', 'pkg:npm/a@1.0.0?checksum=sha256:abcd&download_url=https://host/a@b', 'pkg:npm/a@1.0.0?vcs_url=git%2Bssh%3A%2F%2Fhost%2Fa%40b',
     'pkg:npm/a@1.0.0?vcs_url=https://host%3Fx=@evil.example', 'pkg:npm/a@1.0.0?repository_url=http://localhost:5000&vcs_url=git%2Bhttps://host/a%40b#c/@d'].each do |text|
      expect([remove(text), remove(text, url: false)]).to eq([text, text]), text
    end
  end

  it 'reads URLs in other text', :aggregate_failures do
    ['<a href="https://host">me@example.com</a>', 'See https://host:80/a, or write to me@example.com.', 'See http://localhost:3000, or me@example.com.',
     '[docs](http://localhost:3000) me@example.com', '`http://localhost:80` me@example.com'].each { |text| expect(remove(text, url: false)).to eq(text) }
    expect(remove('See https://user:pw@host/a and https://b, or me@example.com.', url: false)).to eq('See https://host/a and https://b, or me@example.com.')
  end

  it 'refuses a URL whose password can be longer than what it would remove', :aggregate_failures do
    ['https://user:pa/ss@host', 'https://user:pa?ss@host', 'https://user:pa#ss@host', 'https://user:pa\\ss@host', 'https://user:/pa@host', 'https://user:12/ss@host', 'https://user:p@a/b@host/x',
     'pkg:npm/a@1?vcs_url=https://user:p%40a%2Fb@host/x', 'pkg:npm/a@1?vcs_url=https://user:pa&x=ss@host', 'pkg:npm/a@1?vcs_url=https://user:12&x=ss@host', 'pkg:npm/a@1?vcs_url=https://user:pa#ss@host',
     'https://host/?next=https://b.example&email=me@example.com', 'pkg:npm/a@1?vcs_url=https%3A%2F%2Fuser%3Apa%2Fss%40host', 'https://proxy/?u=https%3A%2F%2Fuser%3Apa&ss@host'].each do |text|
      expect { remove(text) }.to raise_error(described_class::Ambiguous), text
    end
    expect { remove('https://user:pa ss@host', url: false) }.to raise_error(described_class::Ambiguous)
  end
end
