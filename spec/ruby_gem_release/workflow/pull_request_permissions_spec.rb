# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/pull_request_permissions'

RSpec.describe RubyGemRelease::Workflow::PullRequestPermissions do
  let(:responses) { { 'actions/permissions/workflow' => { 'can_approve_pull_request_reviews' => true } } }
  let(:branches) { [] }
  let(:api) { instance_double(RubyGemRelease::GitHubAPI) }
  let(:permissions) { described_class.new(branch: 'release/v1.2.3', api: api) }

  before do
    allow(api).to receive(:get) { |path| responses[path] }
    allow(RubyGemRelease::SourceControl::Git).to receive(:command) do |*arguments|
      arguments.first == 'ls-remote' && branches.include?(arguments.last) ? "#{'a' * 40}\t#{arguments.last}\n" : ''
    end
  end

  def ruleset(id, bypass: 'never')
    responses["rulesets/#{id}?includes_parents=true"] = { 'id' => id, 'name' => "Rules #{id}", 'current_user_can_bypass' => bypass }
  end

  it 'verifies the push of the branch and the setting without changing anything', :aggregate_failures do
    expect(permissions.check!).to eq(['Verified GitHub push access to release/v1.2.3', 'Verified GitHub Actions may create pull requests'])
    expect(RubyGemRelease::SourceControl::Git).to have_received(:command).with('push', '--dry-run', '--porcelain', 'origin', 'HEAD:refs/heads/release/v1.2.3')
  end

  it 'refuses a branch named release, which leaves no room for the branch' do
    branches << 'refs/heads/release'
    expect { permissions.check! }.to raise_error(%r{The branch release leaves no room for the branch release/v1\.2\.3 .*; rename or delete it\.})
  end

  it 'refuses a branch that exists before its version is released, and reuses it on a rerun', :aggregate_failures do
    branches << 'refs/heads/release/v1.2.3'
    expect { permissions.check! }.to raise_error('The branch release/v1.2.3 exists, but its version is not released; delete the branch before the release.')
    rerun = described_class.new(branch: 'release/v1.2.3', api: api, finishing: true)
    expect(rerun.check!.first).to eq('Branch release/v1.2.3 is already pushed; a rerun reuses it')
    expect(RubyGemRelease::SourceControl::Git).not_to have_received(:command).with('push', any_args)
  end

  it 'explains a token without write access' do
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).with('push', any_args).and_raise(RuntimeError, 'Git command failed: Permission denied (403)')
    expect { permissions.check! }.to raise_error(%r{cannot push to release/v1\.2\.3; grant contents: write\. Git command failed: Permission denied})
  end

  it 'rejects rules that would stop the creation of the branch, and offers the setting that needs none' do
    responses['rules/branches/release/v1.2.3'] = [
      { 'type' => 'creation', 'ruleset_id' => 1 }, { 'type' => 'pull_request', 'ruleset_id' => 1 }, { 'type' => 'creation', 'ruleset_id' => 2 },
      { 'type' => 'required_status_checks', 'ruleset_id' => 3, 'parameters' => { 'do_not_enforce_on_create' => true } }
    ]
    ruleset(1)
    ruleset(2, bypass: 'always')
    ruleset(3)
    expect { permissions.check! }.to raise_error(
      'GitHub rules would reject the branch of the release pull request: branch release/v1.2.3: ruleset "Rules 1" requires creation. ' \
      'A release with branch-updates set to none pushes only its tag, and needs no release branch and no pull request.'
    )
  end

  it 'fails when GitHub Actions may not create pull requests' do
    responses['actions/permissions/workflow'] = { 'can_approve_pull_request_reviews' => false }
    expect { permissions.check! }.to raise_error(/GitHub Actions may not create pull requests in this repository; allow it in the Actions settings.*branch-updates set to none/)
  end

  it 'warns when the token cannot read the setting', :aggregate_failures do
    allow(api).to receive(:get).with('actions/permissions/workflow').and_raise(RuntimeError, 'GitHub API request failed (HTTP 403)')
    expect(permissions.check!.last).to match(/\AWarning: the token cannot read .*branch-updates set to none/)
    allow(api).to receive(:get).with('actions/permissions/workflow').and_return(nil)
    expect(permissions.check!.last).to start_with('Warning: ')
  end
end
