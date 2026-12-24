# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/container_target'
require_relative '../../fixtures/image_archive'
require 'tmpdir'

RSpec.describe RubyGemRelease::ContainerTarget::Archive do
  let(:directory) { Dir.mktmpdir }

  after { FileUtils.remove_entry(directory) }

  def read(bytes, **)
    path = File.join(directory, 'image.tar')
    File.binwrite(path, bytes)
    described_class.read(path, **)
  end

  def gunzip(bytes)
    Zlib.gunzip(bytes)
  end

  it 'reads a plain and a gzipped archive as the same image, with layers compressed without a time', :aggregate_failures do
    plain = read(ImageArchive.docker('amd64', 'layer one', 'layer two'))
    packed = read(ImageArchive.docker('amd64', 'layer one', 'layer two', gzip: true))
    expect(plain.manifest).to eq(packed.manifest)
    expect(plain.platform).to eq('os' => 'linux', 'architecture' => 'amd64')
    expect(plain.blobs.size).to eq(3)
    expect(gunzip(plain.layers.first.bytes)).to eq('layer one')
    expect(plain.layers.first.bytes.byteslice(0, 10)).to eq("\x1F\x8B\x08\x00\x00\x00\x00\x00\x00\x03".b)
    expect(plain.layers.first.digest).to eq(ImageArchive.sha(plain.layers.first.bytes))
  end

  it 'pushes the compressed layer of a Docker 25 layout as it is' do
    compressed = Zlib.gzip('the layer', level: 1)
    expect(read(ImageArchive.layout('the layer', compressed: compressed)).layers.first.bytes).to eq(compressed)
  end

  it 'lists each platform once in the index, in a fixed order', :aggregate_failures do
    arm = read(ImageArchive.docker('arm', 'a', variant: 'v7'))
    amd = read(ImageArchive.docker('amd64', 'b'))
    index = described_class.index([arm, amd])
    expect(index).to eq(described_class.index([amd, arm]))
    expect(JSON.parse(index.bytes)['manifests'].map { |entry| entry['platform'] })
      .to eq([{ 'os' => 'linux', 'architecture' => 'amd64' }, { 'os' => 'linux', 'architecture' => 'arm', 'variant' => 'v7' }])
    expect { described_class.index([amd, amd]) }.to raise_error(%r{two container images are for the platform linux/amd64\.}i)
  end

  # The registry and the attestations of released images hold this digest, so these bytes must never change.
  it 'writes the same index bytes for the same image forever', :aggregate_failures do
    compressed = 'H4sIAOxWLWsCA8tJrEwtAgAaIdvkBQAAAA=='.unpack1('m0')
    index = described_class.index([read(ImageArchive.layout('layer', compressed: compressed))])
    expect(index.bytes).to eq('{"schemaVersion":2,"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[' \
                              '{"mediaType":"application/vnd.oci.image.manifest.v1+json",' \
                              '"digest":"sha256:102c2f421bdf581006b5094ff8a44b5cd5fb6a7d3042edfea38715247cbe6bf0","size":400,' \
                              '"platform":{"os":"linux","architecture":"arm64"}}]}')
    expect(index.digest).to eq('sha256:eacaedfdf5e73739d6b409dbe9df4c077adab2af51767c59b21d30a3f5828575')
  end

  def archive_of(layer, diff_id: ImageArchive.sha(layer), config_name: 'config', config: nil)
    config ||= JSON.generate('os' => 'linux', 'architecture' => 'amd64', 'rootfs' => { 'diff_ids' => [diff_id] })
    ImageArchive.tar([ImageArchive.manifest(config_name, ['layer']), [config_name, config], ['layer', layer]])
  end

  it 'reads a configuration under any name, and refuses a digest name that does not match', :aggregate_failures do
    expect(read(archive_of('x')).config.bytes).to include('diff_ids')
    ["#{'0' * 64}.json", "blobs/sha256/#{'0' * 64}"].each do |name|
      expect { read(archive_of('x', config_name: name)) }.to raise_error(/another digest than its name/)
    end
  end

  it 'refuses files that do not describe exactly one intact image', :aggregate_failures do
    {
      'not an archive' => /not a readable tar archive|holds no manifest.json/,
      ImageArchive.tar([]) => /holds no manifest.json/,
      ImageArchive.tar([['manifest.json', '{']]) => /manifest.json is not JSON/,
      ImageArchive.tar([['manifest.json', '[{},{}]']]) => /exactly one image/,
      ImageArchive.tar([['manifest.json', '[{}]']]) => /names no configuration/,
      ImageArchive.tar([ImageArchive.manifest('c', []), %w[c {}]]) => /no operating system/,
      archive_of('x', diff_id: ImageArchive.sha('y')) => /another digest than the configuration lists/,
      archive_of("\x28\xB5\x2F\xFD123".b) => /zstd/,
      archive_of("\x1F\x8Bbroken".b) => /is damaged/,
      archive_of('x', config: JSON.generate('os' => 'linux', 'architecture' => 'amd64')) => /0 layer digests for 1 layers/,
      ImageArchive.tar([%w[a 1], %w[a 2]]) => /holds a twice/,
      ImageArchive.tar([ImageArchive.manifest('gone', [])]) => /holds no gone/
    }.each do |bytes, message|
      expect { read(bytes) }.to raise_error(RubyGemRelease::ContainerTarget::Error, message)
    end
  end

  it 'reads every member of a gzipped layer and archive, and refuses trailing bytes', :aggregate_failures do
    members = Zlib.gzip('lay') + Zlib.gzip('er')
    expect(read(archive_of(members, diff_id: ImageArchive.sha('layer'))).layers.first.bytes).to eq(members)
    archive = ImageArchive.docker('amd64', 'layer')
    expect(read(Zlib.gzip(archive.byteslice(0, 700)) + Zlib.gzip(archive.byteslice(700..))).manifest).to eq(read(archive).manifest)
    expect { read(archive_of(Zlib.gzip('layer') + Zlib.gzip('more'), diff_id: ImageArchive.sha('layer'))) }.to raise_error(/another digest/)
    expect { read(archive_of("#{Zlib.gzip('layer')}junk".b, diff_id: ImageArchive.sha('layer'))) }.to raise_error(/is damaged/)
  end

  it 'follows the link Docker writes for a repeated layer' do
    diff_id = ImageArchive.sha('x')
    config = JSON.generate('os' => 'linux', 'architecture' => 'amd64', 'rootfs' => { 'diff_ids' => [diff_id, diff_id] })
    io = StringIO.new(''.b)
    Gem::Package::TarWriter.new(io) do |writer|
      [ImageArchive.manifest('config', %w[a/layer.tar b/layer.tar]), ['config', config], ['a/layer.tar', 'x']].each do |name, bytes|
        writer.add_file_simple(name, 0o644, bytes.bytesize) { |entry| entry.write(bytes) }
      end
      writer.add_symlink('b/layer.tar', '../a/layer.tar', 0o644)
    end
    expect(read(io.string).layers.map(&:digest).uniq.size).to eq(1)
  end

  it 'refuses an archive or a layer that holds more than the limit', :aggregate_failures do
    expect { read(ImageArchive.tar([['a', 'x' * 4096]]), limit: 1024) }.to raise_error(/image.tar: the image file holds more than 1024 bytes/)
    bomb = Zlib.gzip('x' * 100_000)
    expect { read(archive_of(bomb), limit: 10_000) }.to raise_error(/layer layer holds more than 10000 bytes/)
  end
end
