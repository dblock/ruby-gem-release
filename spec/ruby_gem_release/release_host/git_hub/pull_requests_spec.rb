# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/release_host/github'

RSpec.describe RubyGemRelease::ReleaseHost::GitHub::PullRequests do
  let(:api) { instance_double(RubyGemRelease::GitHubAPI) }
  let(:pulls) { described_class.new(repository: 'Owner/example', api: api) }

  def item(number, repository: 'owner/example', ref: 'release/v1.2.3', state: 'open', merged_at: nil)
    { 'html_url' => "https://github.com/owner/example/pull/#{number}", 'state' => state, 'merged_at' => merged_at, 'merge_commit_sha' => "c#{number}",
      'head' => { 'ref' => ref, 'repo' => repository && { 'full_name' => repository } }, 'base' => { 'ref' => 'master' } }
  end

  it 'finds the pull requests of a branch of the repository, but not those of forks', :aggregate_failures do
    allow(api).to receive(:list).and_return(
      [item(4), item(3, state: 'closed', merged_at: '2026-01-01T00:00:00Z'), item(2, state: 'closed'), item(1, repository: 'fork/example'), item(5, repository: nil), item(6, ref: 'other')]
    )
    found = pulls.from('release/v1.2.3')
    expect(found.map { |pull| [pull.url[/\d+\z/], pull.state, pull.base] }).to eq([['4', :open, 'master'], ['3', :merged, 'master'], ['2', :closed, 'master']])
    expect(found.map { |pull| [pull.open?, pull.merged?] }).to eq([[true, false], [false, true], [false, false]])
    expect(found.map(&:merge_commit)).to eq([nil, 'c3', nil])
    expect(api).to have_received(:list).with('pulls?state=all&head=Owner%3Arelease%2Fv1.2.3&sort=created&direction=desc', required: true, version: '2022-11-28')
  end

  it 'opens a pull request', :aggregate_failures do
    allow(api).to receive(:post).and_return(item(7))
    opened = pulls.open(branch: 'release/v1.2.3', base: 'master', title: 'Release 1.2.3', body: 'Text.')
    expect(opened).to have_attributes(url: 'https://github.com/owner/example/pull/7', state: :open)
    expect(api).to have_received(:post).with('pulls', { 'title' => 'Release 1.2.3', 'body' => 'Text.', 'head' => 'release/v1.2.3', 'base' => 'master' })
  end

  it 'names the setting or the permission to change when GitHub refuses', :aggregate_failures do
    allow(api).to receive(:post).and_raise(RuntimeError, 'GitHub Actions is not permitted to create or approve pull requests')
    expect { pulls.open(branch: 'b', base: 'master', title: 't', body: '') }.to raise_error(/not permitted.*; allow GitHub Actions to create pull requests in the Actions settings/)
    allow(api).to receive(:list).and_raise(RuntimeError, 'HTTP 403: Resource not accessible by integration')
    expect { pulls.from('b') }.to raise_error(/; grant pull-requests: write to the release job\z/)
    allow(api).to receive(:list).and_raise(RuntimeError, 'GitHub API request failed (HTTP 404)')
    expect { pulls.from('b') }.to raise_error(/; grant pull-requests: write to the release job\z/)
    allow(api).to receive(:list).and_raise(RuntimeError, 'HTTP 502')
    expect { pulls.from('b') }.to raise_error('HTTP 502')
  end

  it 'needs a repository' do
    expect { described_class.new(repository: nil, api: api) }.to raise_error(ArgumentError, %r{need a repository: OWNER/REPO})
  end
end
