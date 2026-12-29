# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/pull_request'
require 'ruby-gem-release/release_host/github'
require 'ruby-gem-release/workflow/lifecycle_hooks'
require 'ruby-gem-release/workflow/release_pull_request'

RSpec.describe RubyGemRelease::Workflow::ReleasePullRequest do
  subject(:pull_request) { described_class.new(git: git, host: Struct.new(:pull_requests, :open_pull_request!).new) }

  let(:git) { instance_double(RubyGemRelease::SourceControl::Git) }
  let(:hooks) { RubyGemRelease::Workflow::LifecycleHooks.new }
  let(:release) { Struct.new(:version).new('1.2.3') }

  it 'keeps the class, the stage and the hook of an error in its report', :aggregate_failures do
    hooks.register(:before, :commit_next) { raise KeyError, 'The service is unavailable.' }
    context = Class.new { def with(**) = self }.new
    expect { pull_request.reporting(release) { hooks.run(:commit_next, context) { nil } } }.to raise_error(KeyError) { |error|
      expect(error.message).to eq('Release 1.2.3 is published, but its pull request could not be opened: The service is unavailable. Run the release again from the same commit to open it.')
      expect(hooks.failure_details(error)).to eq(stage: :commit_next, hook: :before, hook_index: 1)
    }
    expect(hooks.failure_details(RuntimeError.new('Another'))).to eq({})
  end

  it 'finishes no release while the version is unknown' do
    expect(pull_request.finishing?(nil)).to be(false)
  end

  context 'when two pull requests brought the last release to the branch' do
    subject(:pull_request) { described_class.new(git: git, host: instance_double(RubyGemRelease::ReleaseHost::GitHub, pull_requests: merged, open_pull_request!: nil)) }

    let(:merged) { %w[first second].map { |commit| RubyGemRelease::PullRequest.new(url: 'https://example.com/pull/1', state: :merged, base: 'master', merge_commit: commit) } }

    before do
      last = Struct.new(:version, :commit).new('1.2.2', 'released')
      allow(git).to receive_messages(unmerged_release: last, repeated_release: last, branch: 'master', head: 'head', finishing?: false, merged_into_branch?: false, release_from: nil)
    end

    it 'accepts a commit that includes one of its merges' do
      allow(git).to receive(:behind?) { |commit| commit == 'second' }
      expect { pull_request.check_merged!('1.2.3') }.not_to raise_error
    end

    it 'refuses a commit without any of its merges, unless it finishes a release whose version is not known yet', :aggregate_failures do
      allow(git).to receive(:behind?).and_return(true)
      ['1.2.3', nil].each { |version| expect { pull_request.check_merged!(version) }.to raise_error(/commit head does not include the merge of the last release 1\.2\.2/) }
      allow(git).to receive(:release_from).with('head').and_return(release)
      expect { pull_request.check_merged!(nil) }.not_to raise_error
    end
  end
end
