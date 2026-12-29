# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/globs'
require 'fileutils'
require 'tmpdir'

RSpec.describe RubyGemRelease::Globs do
  around { |example| Dir.mktmpdir('globs-') { |directory| Dir.chdir(directory) { example.run } } }

  def write(*paths)
    paths.each do |path|
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, '')
    end
  end

  def select(*entries)
    described_class.new(entries, setting: 'files has').select(Dir.pwd)
  end

  it 'matches wildcards inside a segment, and any number of segments only with two stars', :aggregate_failures do
    write('a.txt', '.b.txt', 'x/a.txt', 'x/y/a.txt', 'x/y/C.TXT')
    { '*.txt' => %w[.b.txt a.txt], 'x/?.txt' => %w[x/a.txt], '**/a.txt' => %w[a.txt x/a.txt x/y/a.txt], 'x/**/a.txt' => %w[x/a.txt x/y/a.txt],
      'x/**' => %w[x/a.txt x/y/C.TXT x/y/a.txt], '**' => %w[.b.txt a.txt x/a.txt x/y/C.TXT x/y/a.txt], '**/**/y/*' => %w[x/y/C.TXT x/y/a.txt],
      '{a,.b}.txt' => %w[.b.txt a.txt], 'a{,.txt}' => %w[a.txt], '{x/{a,z},q}.txt' => %w[x/a.txt], '[a-c].txt' => %w[a.txt], '[!b].txt' => %w[a.txt],
      './a.txt' => %w[a.txt] }.each { |entry, paths| expect(select(entry)).to eq(paths), entry }
    ['x?a.txt', 'x[!b]a.txt', 'x[.-0]a.txt', 'A.txt', 'x', 'b.txt'].each do |entry|
      expect { select(entry) }.to raise_error("files has #{entry.inspect}, which matches no file.")
    end
  end

  it 'reads an entry that equals a file name as that name, and other characters as ordinary', :aggregate_failures do
    write('[id].md', 'i.md', '!a', '#a', 'a,b', 'a]', 'a^', 'a&', 'a+')
    { '[id].md' => ['[id].md'], '[di].md' => ['i.md'], '!*' => ['!a'], '#*' => ['#a'], '?,b' => ['a,b'], '?]' => ['a]'], 'a[]]' => ['a]'], 'a[^]' => ['a^'], 'a[&&^]' => ['a&', 'a^'] }.each do |entry, paths|
      expect(select(entry)).to eq(paths), entry
    end
  end

  it 'selects each file once, in order, and needs a file for each entry', :aggregate_failures do
    write('b', 'a')
    expect(select('b', '*')).to eq(%w[a b])
    expect { select('a', '*.zip') }.to raise_error('files has "*.zip", which matches no file.')
  end

  it 'never matches files of Git, and refuses a symbolic link that matches without following others', :aggregate_failures do
    write('.git/a.json', 'real/b.json')
    File.symlink('real', 'linked')
    File.symlink('real/b.json', 'c.json')
    expect(select('*/*.json')).to eq(['real/b.json'])
    expect { select('**/a.json') }.to raise_error(/matches no file/)
    ['*.json', 'c.json', 'linked'].each { |entry| expect { select(entry) }.to raise_error(/must be a regular file, not a symbolic link/) }
  end

  it 'names the setting when a directory cannot be read' do
    write('dist/a')
    File.chmod(0, 'dist')
    expect { select('*') }.to raise_error(/\AThe files of the repository cannot be searched for what files has\. .*dist/) unless Process.uid.zero?
  ensure
    File.chmod(0o755, 'dist')
  end

  it 'refuses malformed entries and those outside the repository', :aggregate_failures do
    { '' => 'empty', '/dist/*' => 'relative path', 'C:/dist/*' => 'relative path', 'dist\\*' => 'backslash', '../*' => '.. segment', 'dist/../a' => '.. segment',
      '{..,dist}/*' => '.. segment', '{src/**,data/**}' => 'whole path segment', 'dist/**.zip' => 'whole path segment', '***' => 'whole path segment',
      '[a' => 'unclosed [', '[]' => 'unclosed [', '[!]' => 'unclosed [', '{a,b' => 'unclosed {', 'a}' => '} without a {', '[z-a]' => 'wrong order' }.each do |entry, reason|
      message = "files has #{entry.inspect}, which is not a path or glob inside the repository: "
      expect { select(entry) }.to raise_error(ArgumentError, /\A#{Regexp.escape(message)}.*#{Regexp.escape(reason)}.*\.\z/), entry
    end
    expect { select('https://user:secret@host/a') }.to raise_error(ArgumentError, 'files has a URL, which must be a path or glob inside the repository.')
  end
end
