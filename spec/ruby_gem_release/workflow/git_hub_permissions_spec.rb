# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/github_permissions'
require 'open3'
require 'tmpdir'

RSpec.describe RubyGemRelease::Workflow::GitHubPermissions do
  let(:responses) { {} }
  let(:api) { instance_double(RubyGemRelease::GitHubAPI) }
  let(:permissions) { described_class.new(branch: 'main', tag: 'v1.2.3', api: api, advise: true) }

  before do
    allow(api).to receive(:get) { |path| responses[path] }
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_return('')
  end

  def ruleset(id, bypass: 'never', **attributes)
    responses["rulesets/#{id}?includes_parents=true"] = { 'id' => id, 'name' => "Rules #{id}", 'current_user_can_bypass' => bypass, **attributes.transform_keys(&:to_s) }
  end

  it 'verifies push access without sending objects when no rules block the release' do
    expect(permissions.check!).to eq(['Verified GitHub push access to main and tag v1.2.3'])
    expect(RubyGemRelease::SourceControl::Git).to have_received(:command).with('push', '--dry-run', '--porcelain', 'origin', 'HEAD:refs/heads/main')
  end

  it 'explains a token without write access' do
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_raise(RuntimeError, 'Git command failed: Permission denied (403)')
    expect { permissions.check! }.to raise_error(/cannot push to main; grant contents: write. Git command failed: Permission denied/)
  end

  it 'rejects branch rules the token cannot bypass and ignores rules it can bypass or that allow the push', :aggregate_failures do
    responses['rules/branches/main'] = [
      { 'type' => 'pull_request', 'ruleset_id' => 1 }, { 'type' => 'required_signatures', 'ruleset_id' => 1 },
      { 'type' => 'required_status_checks', 'ruleset_id' => 2 }, { 'type' => 'deletion', 'ruleset_id' => 3 },
      { 'type' => 'update', 'ruleset_id' => 4 }
    ]
    ruleset(1)
    ruleset(2, bypass: 'always')
    expect { permissions.check! }.to raise_error(
      'GitHub rules would reject the release push: branch main: ruleset "Rules 1" requires pull_request, required_signatures; ' \
      'branch main: ruleset 4 requires update. A release with branch-updates set to pull-request does not satisfy required_signatures, update either. ' \
      'A release with branch-updates set to none pushes only its tag and needs no push to the branch.'
    )
  end

  it 'recommends a pull request when it satisfies the rules', :aggregate_failures do
    responses['rules/branches/main'] = [{ 'type' => 'pull_request', 'ruleset_id' => 1 }]
    ruleset(1, bypass: 'pull_requests_only')
    advice = 'requires pull_request. A pull request satisfies the rules of main: set branch-updates to pull-request, grant pull-requests: write to the release job, ' \
             'and allow GitHub Actions to create pull requests in the Actions settings of the repository. ' \
             'A release with branch-updates set to none pushes only its tag and needs no push to the branch.'
    expect { permissions.check! }.to raise_error(RuntimeError) { |error| expect(error.message).to end_with(advice) }
    allow(api).to receive(:get).with('rules/branches/release/v1.2.3').and_raise(RuntimeError, 'GitHub API request failed (HTTP 500)')
    expect { permissions.check! }.to raise_error(RuntimeError) { |error| expect(error.message).to end_with(advice) }
  end

  it 'does not recommend a pull request when rules refuse its branch', :aggregate_failures do
    responses['rules/branches/main'] = [{ 'type' => 'pull_request', 'ruleset_id' => 1 }]
    %w[v1.2.3 v0.0.0-preflight].each { |tag| responses["rules/branches/release/#{tag}"] = [{ 'type' => 'creation', 'ruleset_id' => 2 }] }
    ruleset(1)
    ruleset(2)
    expect { permissions.check! }.to raise_error(%r{pull-request would not help, because .* its pull request: branch release/v1\.2\.3: ruleset "Rules 2" requires creation\. .*set to none})
    expect { described_class.new(branch: 'main', api: api, advise: true).check! }.to raise_error(%r{branch release/v0\.0\.0-preflight})
    ruleset(2, bypass: 'always')
    expect { permissions.check! }.to raise_error(/A pull request satisfies the rules of main/)
  end

  it 'rejects active tag rulesets matching the release tag unless bypassed or excluded', :aggregate_failures do
    responses['rulesets?includes_parents=true&targets=tag'] = [1, 2, 3, 4, 5].map { |id| { 'id' => id } }
    matching = { 'conditions' => { 'ref_name' => { 'include' => ['refs/tags/v*'], 'exclude' => [] } }, 'enforcement' => 'active', 'rules' => [{ 'type' => 'creation' }] }
    ruleset(1, **matching)
    ruleset(2, **matching, bypass: 'exempt')
    ruleset(3, **matching, enforcement: 'evaluate')
    ruleset(4, **matching, conditions: { 'ref_name' => { 'include' => ['~ALL'], 'exclude' => ['refs/tags/v1.*'] } })
    ruleset(5, **matching, rules: [{ 'type' => 'deletion' }])
    expect { permissions.check! }.to raise_error('GitHub rules would reject the release push: tag v1.2.3: ruleset "Rules 1" requires creation')
  end

  it 'rejects rulesets that would block creating or moving a floating tag', :aggregate_failures do
    permissions = described_class.new(branch: 'main', tag: 'v1.2.3', floating_tags: %w[v1 v1.2], api: api)
    responses['rulesets?includes_parents=true&targets=tag'] = [{ 'id' => 5 }]
    ruleset(5, enforcement: 'active', conditions: { 'ref_name' => { 'include' => ['refs/tags/v*'], 'exclude' => ['refs/tags/v*.*.*'] } },
               rules: [{ 'type' => 'update' }, { 'type' => 'deletion' }])
    expect { permissions.check! }.to raise_error(
      'GitHub rules would reject the release push: tag v1: ruleset "Rules 5" requires update; tag v1.2: ruleset "Rules 5" requires update'
    )
  end

  it 'checks only the tag of a prerelease channel run, which never pushes the branch', :aggregate_failures do
    responses['rules/branches/main'] = [{ 'type' => 'pull_request', 'ruleset_id' => 1 }]
    responses['branches/main'] = { 'protected' => true }
    ruleset(1)
    channel = described_class.new(branch: 'main', tag: 'v1.2.3-next.4', api: api, push: :tag)
    expect(channel.check!).to eq(['Verified GitHub push access to tag v1.2.3-next.4'])
    expect(RubyGemRelease::SourceControl::Git).to have_received(:command).with('push', '--dry-run', '--porcelain', 'origin', 'HEAD:refs/tags/v1.2.3-next.4')
    expect(api).not_to have_received(:get).with('rules/branches/main')
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).with('push', any_args).and_raise(RuntimeError, 'Git command failed: Permission denied (403)')
    expect { channel.check! }.to raise_error(/cannot push to tag v1.2.3-next.4; grant contents: write/)
    expect { described_class.new(branch: 'main', api: api, push: :tag) }.to raise_error(ArgumentError, 'a tag is required to check tag-only permissions')
    expect { described_class.new(branch: 'main', api: api, push: true) }.to raise_error(ArgumentError, 'push must be :branch or :tag')
  end

  it 'reports an already pushed channel tag on a rerun instead of probing a push that would be rejected', :aggregate_failures do
    allow(RubyGemRelease::SourceControl::Git).to receive(:command).with('ls-remote', '--tags', 'origin', 'refs/tags/v1.2.3-next.4').and_return("#{'a' * 40}\trefs/tags/v1.2.3-next.4\n")
    channel = described_class.new(branch: 'main', tag: 'v1.2.3-next.4', api: api, push: :tag)
    expect(channel.check!).to eq(['Tag v1.2.3-next.4 is already pushed; a rerun reuses it'])
    expect(RubyGemRelease::SourceControl::Git).not_to have_received(:command).with('push', any_args)
  end

  context 'when the remote branch has moved past the checked-out commit' do
    let(:directory) { Dir.mktmpdir }

    def git(*)
      output, error, status = Open3.capture3('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', *)
      raise error unless status.success?

      output.strip
    end

    around do |example|
      git('init', '--bare', '--quiet', '-b', 'main', File.join(directory, 'remote.git'))
      git('clone', '--quiet', File.join(directory, 'remote.git'), File.join(directory, 'checkout'))
      Dir.chdir(File.join(directory, 'checkout')) do
        git('commit', '--quiet', '--allow-empty', '-m', 'Source')
        git('push', '--quiet', 'origin', 'HEAD:refs/heads/main')
        git('commit', '--quiet', '--allow-empty', '-m', 'Prepare release 1.2.3')
        git('tag', 'v1.2.3')
        example.run
      end
    ensure
      FileUtils.remove_entry(directory)
    end

    before { allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_call_original }

    it 'accepts a rerun from the source commit once the release commit and tag are pushed', :aggregate_failures do
      git('push', '--quiet', 'origin', 'HEAD:refs/heads/main', 'refs/tags/v1.2.3')
      git('checkout', '--quiet', '--detach', 'HEAD^')
      expect(permissions.check!).to eq(['Verified GitHub push access to main and tag v1.2.3'])
      expect(git('ls-remote', 'origin', 'refs/heads/main')).to start_with(git('rev-parse', 'v1.2.3'))
    end

    it 'accepts a rerun when the checkout names another version', :aggregate_failures do
      git('push', '--quiet', 'origin', 'HEAD:refs/heads/main', 'refs/tags/v1.2.3')
      git('checkout', '--quiet', '--detach', 'HEAD^')
      other = described_class.new(branch: 'main', tag: 'v1.2.2', api: api)
      expect(other.check!).to eq(['Verified GitHub push access to main and tag v1.2.2'])
    end

    it 'refuses a stale run although the previous release tag is pushed' do
      git('tag', 'v1.2.2', 'HEAD^')
      git('push', '--quiet', 'origin', 'HEAD^:refs/heads/main', 'refs/tags/v1.2.2')
      git('checkout', '--quiet', '--detach', 'v1.2.2')
      git('commit', '--quiet', '--allow-empty', '-m', 'Stale')
      stale = git('rev-parse', 'HEAD')
      git('checkout', '--quiet', '--detach', 'v1.2.2')
      git('commit', '--quiet', '--allow-empty', '-m', 'Merged since')
      git('push', '--quiet', 'origin', 'HEAD:refs/heads/main')
      git('checkout', '--quiet', '--detach', stale)
      previous = described_class.new(branch: 'main', tag: 'v1.2.2', api: api)
      expect { previous.check! }.to raise_error(/\Amain has moved past the checked-out commit/)
    end

    it 'says that the branch moved, without blaming the token, when the release tag is not pushed' do
      git('push', '--quiet', 'origin', 'HEAD:refs/heads/main')
      git('checkout', '--quiet', '--detach', 'HEAD^')
      expect { permissions.check! }.to raise_error(/\Amain has moved past the checked-out commit.*recover by hand.*start a new run/)
    end
  end

  it 'skips tag rules when the release tag is unknown' do
    expect(described_class.new(branch: 'main', api: api).check!).to eq(['Verified GitHub push access to main'])
    expect(api).not_to have_received(:get).with('rulesets?includes_parents=true&targets=tag')
  end

  it 'warns about branch protection it cannot inspect', :aggregate_failures do
    responses['branches/main'] = { 'name' => 'main', 'protected' => true }
    expect(described_class.new(branch: 'main', api: api, advise: true).check!.last).to match(/\AWarning: main has branch protection.*a dry run cannot.*set branch-updates to pull-request, grant.*set to none pushes only its tag and needs no push to the branch\.\z/)
    without = described_class.new(branch: 'main', api: api)
    expect(without.check!.last).to end_with('a refused push fails after publication.')
    responses['branches/main']['protection'] = { 'enabled' => false }
    expect(permissions.check!).to eq(['Verified GitHub push access to main and tag v1.2.3'])
    responses['rules/branches/main'] = [{ 'type' => 'pull_request', 'ruleset_id' => 1 }]
    expect { without.check! }.to raise_error(/ruleset 1 requires pull_request\z/)
  end

  it 'escapes the branch in the paths of the API' do
    described_class.new(branch: 'fix#1/a', api: api).check!
    expect(api).to have_received(:get).with('rules/branches/fix%231/a')
  end

  it 'requires a default branch' do
    expect { described_class.new(branch: '', api: api) }.to raise_error(ArgumentError, /default branch/)
  end
end
