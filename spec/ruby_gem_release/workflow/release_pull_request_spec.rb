# frozen_string_literal: true

require 'spec_helper'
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
end
