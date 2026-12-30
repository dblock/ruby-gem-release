# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'ruby-gem-release/workflow/preflight'
require 'ruby-gem-release/publisher/ruby_gems'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/workflow/pull_requests'

RSpec.describe RubyGemRelease::Workflow::Preflight do
  let(:output) { StringIO.new }
  let(:provider) { RubyGemRelease::ExecutionProvider.new(environment: { 'RUBYGEMS_OWNER_ID' => '123' }) }
  let(:credentials) { instance_double(RubyGemRelease::Workflow::RubyGemsCredentials) }

  it 'verifies RubyGems Trusted Publishing with the configured owner and reports what matched' do
    allow(RubyGemRelease::Workflow::RubyGemsCredentials).to receive(:new).with(owner: '123', provider: provider).and_return(credentials)
    allow(credentials).to receive(:check!).and_return('repository' => 'owner/example', 'environment' => 'release', 'scopes' => ['push_rubygem'])
    described_class.new(publisher: RubyGemRelease::Publisher::RubyGems.new, provider: provider, output: output).check!
    expect(output.string).to eq("Verified RubyGems Trusted Publishing: repository owner/example; environment release; scopes push_rubygem\n" \
                                "Skipped GitHub permissions: not running on GitHub Actions\n")
  end

  it 'skips the check for destinations without RubyGems authentication' do
    allow(RubyGemRelease::Workflow::RubyGemsCredentials).to receive(:new)
    described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output).check!
    expect(output.string).to eq("Skipped RubyGems Trusted Publishing: the publisher does not use RubyGems authentication\n" \
                                "Skipped GitHub permissions: not running on GitHub Actions\n")
    expect(RubyGemRelease::Workflow::RubyGemsCredentials).not_to have_received(:new)
  end

  it 'propagates a failed check' do
    allow(RubyGemRelease::Workflow::RubyGemsCredentials).to receive(:new).and_return(credentials)
    allow(credentials).to receive(:check!).and_raise('Credential request failed (HTTP 404)')
    expect { described_class.new(publisher: RubyGemRelease::Publisher::RubyGems.new, provider: provider, output: output).check! }
      .to raise_error(/HTTP 404/)
    expect(output.string).to eq('')
  end

  it 'skips RubyGems Trusted Publishing when a channel prerelease is published only to GitHub' do
    allow(RubyGemRelease::Workflow::RubyGemsCredentials).to receive(:new)
    channel = RubyGemRelease::ExecutionProvider.new(environment: { 'INPUT_VERSION' => 'next' })
    expect { described_class.new(publisher: RubyGemRelease::Publisher::RubyGems.new, destinations: true) }.to raise_error(ArgumentError, 'destinations must be a list of :github and :rubygems')
    described_class.new(publisher: RubyGemRelease::Publisher::RubyGems.new, provider: channel, output: output, destinations: %i[github]).check!
    expect(output.string.lines.first).to eq("Skipped RubyGems Trusted Publishing: the next prerelease is published only to GitHub\n")
    expect(RubyGemRelease::Workflow::RubyGemsCredentials).not_to have_received(:new)
  end

  it 'says when a stable release is published only to GitHub' do
    described_class.new(publisher: RubyGemRelease::Publisher::RubyGems.new, provider: RubyGemRelease::ExecutionProvider.new(environment: { 'INPUT_VERSION' => '' }), output: output, destinations: %i[github]).check!
    expect(output.string.lines.first).to eq("Skipped RubyGems Trusted Publishing: this release is published only to GitHub\n")
  end

  context 'with GitHub Actions' do
    let(:environment) { { 'GITHUB_ACTIONS' => 'true', 'DEFAULT_BRANCH' => 'main', 'GITHUB_REPOSITORY' => 'owner/example', 'GEMSPEC_VERSION' => '1.2.3', 'INPUT_VERSION' => '' } }
    let(:provider) { RubyGemRelease::ExecutionProvider::GitHub.new(environment: environment) }
    let(:permissions) { instance_double(RubyGemRelease::Workflow::GitHubPermissions, check!: ['Verified GitHub push access to main and tag v1.2.3']) }

    before { allow(RubyGemRelease::Workflow::GitHubPermissions).to receive(:new).and_return(permissions) }

    it 'checks the default branch and the captured release tag' do
      described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output).check!
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(branch: 'main', tag: 'v1.2.3', push: :branch, floating_tags: [], api: an_instance_of(RubyGemRelease::GitHubAPI), advise: false)
      expect(output.string.lines.last).to eq("Verified GitHub push access to main and tag v1.2.3\n")
    end

    it 'checks the floating tags the release moves' do
      described_class.new(publisher: instance_double(RubyGemRelease::Publisher::RubyGems, authentication: 'none'), provider: provider,
                          output: output, floating_tags: %i[major minor]).check!
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(floating_tags: %w[v1 v1.2]))
    end

    it 'checks only the push of the tag for a tag-only release, whose version file is a placeholder', :aggregate_failures do
      environment['INPUT_VERSION'] = '1.4.0'
      changelog = instance_double(RubyGemRelease::Changelog::KeepAChangelog, released?: true)
      described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output, tag_only: true, dated_changelog: changelog, floating_tags: %i[major]).check!
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(tag: 'v1.4.0', push: :tag, floating_tags: %w[v1]))
      expect(output.string).to start_with("Skipped branch push checks: a tag-only release pushes only its tag\nVerified the dated changelog section for 1.4.0\n")
    end

    it 'checks the push of a placeholder tag when commits choose the version of a tag-only release' do
      described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output, tag_only: true, floating_tags: %i[major]).check!
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(tag: 'v0.0.0-preflight', push: :tag, floating_tags: %w[v0]))
    end

    it 'fails a tag-only release without the dated changelog section' do
      environment['INPUT_VERSION'] = '1.4.0'
      changelog = instance_double(RubyGemRelease::Changelog::KeepAChangelog, released?: false)
      preflight = described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output, tag_only: true, dated_changelog: changelog)
      expect { preflight.check! }.to raise_error(ArgumentError, /the changelog has no dated section for 1\.4\.0/)
    end

    context 'with a release pull request' do
      before do
        allow(pull_request).to receive_messages(preflight: ['Verified the last one'], finishing?: true)
        allow(RubyGemRelease::Workflow::PullRequestPermissions).to receive(:new)
          .and_return(instance_double(RubyGemRelease::Workflow::PullRequestPermissions, check!: ['Verified the setting']))
      end

      def pull_request
        @pull_request ||= instance_double(RubyGemRelease::Workflow::ReleasePullRequest)
      end

      def check(**options)
        described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output, pull_request: pull_request, **options).check!
      end

      it 'checks the tag, the last pull request, and the branch and setting of the new one', :aggregate_failures do
        check
        expect(pull_request).to have_received(:preflight).with('1.2.3', channel: nil)
        expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(tag: 'v1.2.3', push: :tag))
        expect(RubyGemRelease::Workflow::PullRequestPermissions).to have_received(:new).with(branch: 'release/v1.2.3', api: an_instance_of(RubyGemRelease::GitHubAPI), finishing: true)
        expect(output.string).to start_with("Verified the last one\n").and end_with("Verified the setting\n")
      end

      it 'checks a placeholder when commits choose the version', :aggregate_failures do
        check(semantic: true, floating_tags: %i[major])
        expect(pull_request).to have_received(:preflight).with(nil, channel: nil)
        expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(tag: 'v0.0.0-preflight', floating_tags: %w[v0]))
        expect(RubyGemRelease::Workflow::PullRequestPermissions).to have_received(:new).with(hash_including(branch: 'release/v0.0.0-preflight'))
      end

      it 'needs no branch and no setting for a channel, which opens none', :aggregate_failures do
        environment.merge!('INPUT_VERSION' => 'next', 'RELEASE_CHANNEL_VERSION' => '1.2.3.pre.next.4')
        check
        expect(pull_request).to have_received(:preflight).with('1.2.3.pre.next.4', channel: 'next')
        expect(RubyGemRelease::Workflow::PullRequestPermissions).not_to have_received(:new)
      end
    end

    it 'checks only the push of the computed channel tag for a prerelease channel run' do
      environment.merge!('INPUT_VERSION' => 'next', 'RELEASE_CHANNEL_VERSION' => '1.2.3.pre.next.4')
      described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output).check!
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(branch: 'main', tag: 'v1.2.3-next.4', push: :tag))
    end

    it 'checks the release branch in place of the default branch when one is given' do
      described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output, branch: '1-2-stable').check!
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(branch: '1-2-stable', tag: 'v1.2.3'))
    end

    it 'checks the selected release version tag and omits the tag when no version is known' do
      environment['INPUT_VERSION'] = '2.0.0'
      described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output).check!
      environment.merge!('INPUT_VERSION' => '', 'GEMSPEC_VERSION' => '')
      described_class.new(publisher: RubyGemRelease::Publisher.new, provider: provider, output: output).check!
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(tag: 'v2.0.0')).ordered
      expect(RubyGemRelease::Workflow::GitHubPermissions).to have_received(:new).with(hash_including(tag: nil)).ordered
    end
  end
end
