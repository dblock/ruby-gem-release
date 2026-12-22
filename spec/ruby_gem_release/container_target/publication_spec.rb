# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/container_target'
require_relative '../../fixtures/image_archive'
require_relative '../../fixtures/memory_repository'
require 'tmpdir'

RSpec.describe RubyGemRelease::ContainerTarget::Publication do
  let(:images) do
    Dir.mktmpdir do |directory|
      %w[amd64 arm64].map do |architecture|
        path = File.join(directory, architecture)
        File.binwrite(path, ImageArchive.docker(architecture, 'shared', architecture))
        RubyGemRelease::ContainerTarget::Archive.read(path)
      end
    end
  end
  let(:index) { RubyGemRelease::ContainerTarget::Archive.index(images).digest }
  let(:other) { "sha256:#{'1' * 64}" }

  def publication(repository, version = '1.2.3')
    described_class.new(repository: repository, images: images, version: version)
  end

  it 'writes blobs once, then image manifests, the index, and the tags, and rewrites nothing on a rerun', :aggregate_failures do
    repository = MemoryRepository.new
    expect(publication(repository).publish!).to eq(%w[1.2.3 1.2 latest])
    references = repository.writes.map { |write| write.split.first }
    expect(references).to eq((['blob'] * 5) + (['manifest'] * 6))
    expect(repository.writes.drop(5)).to eq([*images.map { |image| "manifest #{image.manifest.digest}" }, "manifest #{index}",
                                             'manifest 1.2.3', 'manifest 1.2', 'manifest latest'])
    repository.writes.clear
    expect(publication(repository).publish!).to eq(%w[1.2.3 1.2 latest])
    expect(repository.writes).to be_empty
  end

  it 'writes only what a partial publication lacks' do
    repository = MemoryRepository.new
    publication(repository).publish!
    repository.manifests.delete('latest')
    repository.writes.clear
    publication(repository).publish!
    expect(repository.writes).to eq(['manifest latest'])
  end

  it 'never replaces a published version, and writes nothing', :aggregate_failures do
    repository = MemoryRepository.new('1.2.3' => other)
    expect { publication(repository).publish! }.to raise_error(/1.2.3 already holds #{other}.*never replaced/)
    expect { publication(repository).check! }.to raise_error(/never replaced/)
    expect(repository.writes).to be_empty
  end

  it 'leaves latest and major.minor on a higher version', :aggregate_failures do
    {
      [] => %w[1.2.3 1.2 latest], %w[1.2.4 1.1.9] => %w[1.2.3], %w[1.3.0] => %w[1.2.3 1.2], %w[2.0.0 1.2.1] => %w[1.2.3 1.2],
      %w[1.2.2 1.1.0 0.9.0] => %w[1.2.3 1.2 latest], %w[1.2.10] => %w[1.2.3], %w[1.2.4.rc1 9.0 v9.0.0 latest] => %w[1.2.3 1.2 latest]
    }.each do |existing, expected|
      expect(RubyGemRelease::ContainerTarget::Tags.for('1.2.3', existing)).to eq(expected), "for #{existing}"
    end
    repository = MemoryRepository.new('2.0.0' => other, 'latest' => other)
    publication(repository).publish!
    expect(repository.manifests['latest']).to eq(other)
  end

  it 'decides the tags again after the uploads, so a concurrent release keeps latest', :aggregate_failures do
    repository = MemoryRepository.new
    repository.concurrent = { '2.0.0' => other, 'latest' => other }
    expect(publication(repository).publish!).to eq(%w[1.2.3 1.2])
    expect(repository.manifests['latest']).to eq(other)
  end

  it 'does not replace a version tag taken during the uploads' do
    repository = MemoryRepository.new
    repository.concurrent = { '1.2.3' => other }
    expect { publication(repository).publish! }.to raise_error(/never replaced/)
  end

  it 'fails when a tag does not hold the index afterwards' do
    repository = MemoryRepository.new
    repository.drop = '1.2'
    expect { publication(repository).publish! }.to raise_error(/tag 1.2 does not hold/)
  end

  it 'publishes nothing for a suffixed version and does not read the repository', :aggregate_failures do
    ['1.2.0.rc1', '1.2.0.pre.next.3'].each do |version|
      expect(publication(nil, version).publish!).to eq([])
      expect(publication(nil, version).check!).to be_nil
    end
  end
end
