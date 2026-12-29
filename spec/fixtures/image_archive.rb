# frozen_string_literal: true

require 'digest'
require 'json'
require 'rubygems/package'
require 'stringio'
require 'zlib'

# Writes `docker save` archives for specs.
module ImageArchive
  module_function

  def sha(bytes)
    "sha256:#{Digest::SHA256.hexdigest(bytes)}"
  end

  def tar(files)
    io = StringIO.new(''.b)
    Gem::Package::TarWriter.new(io) do |writer|
      files.each { |name, bytes| writer.add_file_simple(name, 0o644, bytes.bytesize) { |entry| entry.write(bytes) } }
    end
    io.string
  end

  # A layer with the files, whose contents are text, `:link`, `:directory`, or `{ link: target }`.
  def layer(files)
    io = StringIO.new(''.b)
    Gem::Package::TarWriter.new(io) { |writer| files.each { |name, contents| add(writer, name, contents) } }
    io.string
  end

  # The layer with another type for its first entry, such as a record that names the next one.
  def retype(layer, type)
    header = layer.byteslice(0, 512)
    header[156] = type
    header[148, 8] = ' ' * 8
    header[148, 8] = format("%06o\0 ", header.sum(32))
    header + layer.byteslice(512..)
  end

  def add(writer, name, contents)
    case contents
    when :link then writer.add_symlink(name, '/elsewhere', 0o777)
    when Hash then writer.add_symlink(name, contents.fetch(:link), 0o777)
    when :directory then writer.mkdir(name, 0o755)
    else writer.add_file_simple(name, 0o644, contents.bytesize) { |entry| entry.write(contents) }
    end
  end

  # The classic layout: <digest>.json and <digest>.tar with uncompressed layers.
  def docker(architecture, *layers, gzip: false, variant: nil)
    diff_ids = layers.map { |layer| sha(layer) }
    config = JSON.generate({ 'architecture' => architecture, 'os' => 'linux', 'variant' => variant, 'rootfs' => { 'diff_ids' => diff_ids } }.compact)
    names = diff_ids.map { |id| "#{id.delete_prefix('sha256:')}.tar" }
    archive = tar([manifest("#{sha(config).delete_prefix('sha256:')}.json", names), ["#{sha(config).delete_prefix('sha256:')}.json", config], *names.zip(layers)])
    gzip ? Zlib.gzip(archive) : archive
  end

  # The layout of Docker 25 and newer: names under blobs/sha256 and layers kept compressed.
  def layout(layer, compressed: Zlib.gzip(layer))
    config = JSON.generate('architecture' => 'arm64', 'os' => 'linux', 'rootfs' => { 'diff_ids' => [sha(layer)] })
    config_name = "blobs/sha256/#{sha(config).delete_prefix('sha256:')}"
    layer_name = "blobs/sha256/#{sha(compressed).delete_prefix('sha256:')}"
    tar([manifest(config_name, [layer_name]), [config_name, config], [layer_name, compressed]])
  end

  def manifest(config, layers)
    ['manifest.json', JSON.generate([{ 'Config' => config, 'RepoTags' => ['example:1'], 'Layers' => layers }])]
  end
end
