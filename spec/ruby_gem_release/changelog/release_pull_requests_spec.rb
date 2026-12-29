# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/changelog/release_pull_requests'

RSpec.describe RubyGemRelease::Changelog::ReleasePullRequests do
  let(:url) { 'https://github.com/owner/example/pull' }
  let(:last) { '**Full Changelog**: https://github.com/owner/example/compare/v1.0.0...v1.1.0' }

  it 'leaves out release pull requests, also as a first contribution, and the headings that become empty' do
    notes = <<~MARKDOWN
      ## What's Changed

      ### Features

      * Add a feature by @dev in #{url}/2

      ### Other Changes

      * Release 1.0.0 by @github-actions[bot] in #{url}/1

      ## New Contributors

      * @github-actions[bot] made their first contribution in #{url}/1

      #{last}
    MARKDOWN
    expect(described_class.strip(notes)).to eq("## What's Changed\n\n### Features\n\n* Add a feature by @dev in #{url}/2\n\n#{last}")
  end

  it 'leaves nothing but the comparison when no other pull request was merged' do
    expect(described_class.strip("## What's Changed\n\n### Other\n* Release 1.0.0 by @dev in #{url}/1\n\n\n#{last}")).to eq(last)
  end

  it 'returns other notes unchanged, with a title that only looks like a release' do
    notes = "## What's Changed\n* Release notes by @dev in #{url}/1\n* Release 1.0.0 to staging by @dev in #{url}/2\n\n\n## Empty\n"
    expect(described_class.strip(notes)).to be(notes)
  end
end
