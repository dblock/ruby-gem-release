# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/version/channel'

RSpec.describe RubyGemRelease::Version::Channel do
  it 'accepts lowercase names with digits and hyphens that start with a letter', :aggregate_failures do
    %w[next beta2 next-gen release-2].each { |name| expect(described_class.check!(name)).to eq(name) }
  end

  it 'rejects other names, including ones without a valid RubyGems form', :aggregate_failures do
    [nil, '', 'Next', '2next', '-next', 'next_gen', 'next.gen', 'next gen', 'next-', 'next--gen', 'next-01', "next\n", :next].each do |name|
      expect { described_class.check!(name) }.to raise_error(ArgumentError, /invalid prerelease channel.*lowercase letters, digits, and hyphens/)
    end
  end

  it 'maps the SemVer tag version to a RubyGems version, with hyphens of the name as dots', :aggregate_failures do
    expect(described_class.semver('0.2.0', 'next', 14)).to eq('0.2.0-next.14')
    expect(described_class.gem_version('0.2.0', 'next', 14)).to eq('0.2.0.pre.next.14')
    expect(described_class.gem_version('0.2.0', 'next-gen', 3)).to eq('0.2.0.pre.next.gen.3')
    expect(Gem::Version.new(described_class.semver('0.2.0', 'next', 14)).to_s).to eq('0.2.0.pre.next.14')
    expect(Gem::Version.new('0.2.0.pre.next.14')).to be < Gem::Version.new('0.2.0')
  end

  it 'reads the base and number of a version of the channel only', :aggregate_failures do
    expect(described_class.parse('0.2.0.pre.next.14', 'next')).to eq(['0.2.0', 14])
    expect(described_class.parse('0.2.0.pre.next.gen.3', 'next-gen')).to eq(['0.2.0', 3])
    expect(%w[0.2.0 0.2.0.rc1 0.2.0.pre.next 0.2.0.pre.beta.1 0.2.0.pre.next.01 02.0.0.pre.next.1].map { |version| described_class.parse(version, 'next') }).to all(be_nil)
  end

  it 'names the tag in SemVer form only for a version of the run channel', :aggregate_failures do
    expect(described_class.tag('0.2.0.pre.next.14', name: 'next')).to eq('v0.2.0-next.14')
    expect(described_class.tag('0.2.0.pre.next.gen.3', name: 'next-gen')).to eq('v0.2.0-next-gen.3')
    expect(described_class.tag('0.2.0.pre.next.14', name: nil)).to eq('v0.2.0.pre.next.14')
    expect(described_class.tag('0.2.0.pre.beta.1', name: 'next')).to eq('v0.2.0.pre.beta.1')
    expect(described_class.tag('0.2.0', name: 'next')).to eq('v0.2.0')
  end

  it 'reads the run channel from a version input that starts with a letter and checks it against the declared ones', :aggregate_failures do
    expect(%w[next Next 1.2.0 1.2.0.rc1].map { |version| described_class.name?(version) } + [described_class.name?('')]).to eq([true, true, false, false, false])
    expect(described_class.current({})).to be_nil
    expect(described_class.current('INPUT_VERSION' => '1.2.3')).to be_nil
    expect(described_class.current('INPUT_VERSION' => 'next')).to eq('next')
    expect { described_class.current('INPUT_VERSION' => 'Next') }.to raise_error(ArgumentError, /invalid prerelease channel "Next"/)
    expect { described_class.current('INPUT_VERSION' => 'next.1') }.to raise_error(ArgumentError) { |error| expect(error.message).not_to include('starts with a digit') }
    expect { described_class.current('INPUT_VERSION' => 'V1.2.0') }.to raise_error(ArgumentError, /a version starts with a digit/)
    expect { described_class.current('INPUT_VERSION' => 'v1.2.0') }.to raise_error(ArgumentError, /"v1.2.0": .*leading zeros; a version starts with a digit, such as 1.2.0\z/)
    expect { described_class.current('INPUT_VERSION' => 'patch') }.to raise_error(ArgumentError, /"patch": major, minor, patch are reserved version words/)
    expect(described_class.requested({ 'INPUT_VERSION' => 'next' }, channels: %w[beta next])).to eq('next')
    expect(described_class.requested({ 'INPUT_VERSION' => '1.2.3' }, channels: nil)).to be_nil
    expect { described_class.requested({ 'INPUT_VERSION' => 'next' }, channels: %w[beta nightly]) }
      .to raise_error(ArgumentError, 'version next names no declared prerelease channel; declared channels: beta, nightly')
    expect { described_class.requested({ 'INPUT_VERSION' => 'next-gen' }, channels: []) }
      .to raise_error(ArgumentError, "version next-gen names no declared prerelease channel; declared channels: none; declare it with channels: { 'next-gen': RubyGemRelease::Channel.new }")
    expect { described_class.requested({ 'INPUT_VERSION' => 'next' }, channels: nil, unsupported: 'Workflow::ReviewedRubyGem') }
      .to raise_error(ArgumentError, 'Workflow::ReviewedRubyGem does not support prerelease channels, such as version next')
  end

  it 'reads the declared channel of an exact build version, and leaves any other prerelease alone', :aggregate_failures do
    requested = ->(version, channels = %w[next next-gen next-2]) { described_class.requested({ 'INPUT_VERSION' => version }, channels: channels) }
    expect(%w[1.2.0.pre.next.3 1.2.0.pre.next.gen.3 1.2.0.pre.next.2.3].map { |version| requested.call(version) }).to eq(%w[next next-gen next-2])
    expect(%w[1.2.0.rc1 1.2.0.pre.3 1.2.0.pre.next 1.2.0.pre.beta.1 1.2.0.next.3].map { |version| requested.call(version) }).to all(be_nil)
    expect([[], nil].map { |channels| requested.call('1.2.0.pre.next.3', channels) }).to all(be_nil)
  end

  it 'reads the run channel from an exact version only after capture found it to be a build', :aggregate_failures do
    current = ->(version, build) { described_class.current('INPUT_VERSION' => version, 'RELEASE_CHANNEL_VERSION' => build) }
    expect(current.call('1.2.0.pre.next.3', '1.2.0.pre.next.3')).to eq('next')
    expect(current.call('1.2.0.pre.next.gen.3', '1.2.0.pre.next.gen.3')).to eq('next-gen')
    expect(current.call('1.2.0.pre.next.3', '')).to be_nil
    expect(current.call('1.2.0.pre.next.3', '1.2.0.pre.next.2')).to be_nil
    expect(current.call('', '')).to be_nil
  end

  it 'numbers the next build from the channel tags of the base', :aggregate_failures do
    tags = { 'v0.2.0-next.2' => 'a', 'v0.2.0-next.7' => 'b', 'v0.2.0-beta.9' => 'c', 'v0.3.0-next.12' => 'd', 'v0.2.0' => 'e', 'v0.2.0.pre.next.10' => 'f' }
    expect(described_class.next_number({}, base: '0.2.0', name: 'next')).to eq(1)
    expect(described_class.next_number(tags, base: '0.2.0', name: 'next')).to eq(8)
  end

  it 'matches exactly the tags of the channel', :aggregate_failures do
    pattern = described_class.tag_pattern('next')
    expect(%w[v0.2.0-next.1 v1.10.0-next.14].map { |tag| pattern.match(tag)&.captures }).to eq([%w[0.2.0 1], %w[1.10.0 14]])
    expect(%w[v0.2.0 v0.2.0-next-gen.1 v0.2.0-beta.1 v0.2.0.pre.next.1 v0.2.0-next.1.1 v0.2.0-next.01 0.2.0-next.1 v0.2.0-next.x].grep(pattern)).to be_empty
    expect(described_class.tag_pattern('next', base: '0.2.0').match?('v0.3.0-next.1')).to be(false)
  end
end
