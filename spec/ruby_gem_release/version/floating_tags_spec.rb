# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/version/floating_tags'

RSpec.describe RubyGemRelease::Version::FloatingTags do
  it 'names the tags of a stable version', :aggregate_failures do
    expect(described_class.names('1.2.3', %i[major minor])).to eq(%w[v1 v1.2])
    expect(described_class.names('0.4.0', %i[minor])).to eq(%w[v0.4])
  end

  it 'names no tags for a prerelease' do
    expect(described_class.names('1.2.0.rc1', %i[major minor])).to eq([])
  end

  it 'accepts strings or symbols' do
    expect(described_class.check!(%w[major minor])).to eq(%i[major minor])
  end

  it 'rejects anything but a nonempty list of distinct kinds', :aggregate_failures do
    [true, :major, [], %i[patch], %i[major major], [1]].each do |value|
      expect { described_class.check!(value) }.to raise_error(ArgumentError, 'floating_tags must be a nonempty list of distinct :major and :minor.')
    end
  end
end
