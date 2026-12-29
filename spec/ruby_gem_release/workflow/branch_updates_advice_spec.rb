# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/branch_updates_advice'

RSpec.describe RubyGemRelease::Workflow::BranchUpdatesAdvice do
  let(:responses) { { '' => { 'default_branch' => 'main' }, 'branches/main' => { 'protected' => false } } }
  let(:protection) { ['404', { 'message' => 'Branch not protected' }] }
  let(:api) { instance_double(RubyGemRelease::GitHubAPI) }
  let(:setup) { described_class::PULL_REQUEST_SETUP }
  let(:tag_only) { "#{described_class::TAG_ONLY}." }

  before do
    allow(api).to receive(:get) { |path| responses[path] }
    allow(api).to receive(:lookup).with('branches/main/protection') { protection }
  end

  def messages(updates = :push, branches: nil)
    described_class.new(updates: updates, branches: branches, api: api).messages
  end

  def rules(branch, *types, **attributes)
    responses["rules/branches/#{branch}"] = types.map { |type| { 'type' => type, 'ruleset_id' => 1, **attributes.transform_keys(&:to_s) } }
  end

  def protect(settings)
    responses['branches/main'] = { 'protected' => true }
    protection.replace(['200', settings])
  end

  it 'has no advice when nothing refuses the push', :aggregate_failures do
    expect(messages).to eq([])
    rules('main', 'deletion', 'non_fast_forward')
    responses['branches/main'] = { 'protected' => true }
    expect(messages).to eq([])
  end

  it 'recommends a pull request for rules that one satisfies, whatever the person can bypass', :aggregate_failures do
    rules('main', 'pull_request', 'required_status_checks', 'pull_request')
    expect(messages).to eq(["main requires pull_request, required_status_checks. Unless the release token bypasses that, #{setup}. The first dry run confirms it. #{tag_only}"])
    expect(api).not_to have_received(:get).with(/\Arulesets/)
  end

  it 'adds the rules that would refuse the branch of the pull request' do
    rules('main', 'pull_request')
    rules('release/v0.0.0-preflight', 'creation')
    expect(messages.first).to include("#{setup}. The rules of release/ branches must allow the branch of the pull request too, and they require creation. The first")
  end

  it 'recommends only a tag for rules that refuse a pull request too', :aggregate_failures do
    rules('main', 'pull_request', 'update')
    expect(messages.first).to include('neither a push nor a pull request of a release satisfies update.').and end_with(tag_only)
    expect(messages.first).not_to include('set branch-updates to pull-request')
  end

  it 'reads classic protection, which a dry run cannot confirm', :aggregate_failures do
    protect('required_pull_request_reviews' => {}, 'required_signatures' => { 'enabled' => false }, 'lock_branch' => { 'enabled' => false })
    expect(messages).to eq(["main requires pull_request. Unless the release token bypasses that, #{setup}. " \
                            "A dry run cannot confirm it, because the release token cannot read classic branch protection. #{tag_only}"])
    rules('main', 'required_status_checks')
    expect(messages.first).to start_with('main requires required_status_checks, pull_request.').and include('confirms it for rulesets, but not for classic branch protection.')
    protect('required_status_checks' => {}, 'required_signatures' => { 'enabled' => true }, 'restrictions' => {}, 'lock_branch' => { 'enabled' => true })
    expect(messages.first).to include('satisfies required_signatures, push restrictions, a locked branch.')
  end

  it 'says when classic protection is not readable', :aggregate_failures do
    [['404', { 'message' => 'Not Found' }], ['403', { 'message' => 'Forbidden' }]].each do |answer|
      protect({})
      protection.replace(answer)
      expect(messages).to eq(["main has branch protection, which needs admin access to read. If it requires pull requests or status checks, #{setup}. #{tag_only}"])
    end
    rules('main', 'pull_request')
    expect(messages.first).to start_with('main requires pull_request.').and include('but not for classic branch protection.')
  end

  it 'ignores the protected flag that only rulesets set', :aggregate_failures do
    responses['branches/main'] = { 'protected' => true, 'protection' => { 'enabled' => false } }
    expect(messages).to eq([])
    expect(api).not_to have_received(:lookup)
  end

  it 'does not take a failed request for missing access' do
    protect({})
    protection.replace(['500', { 'message' => 'Server Error' }])
    expect(messages).to eq(['Could not read the rules of main, so check them yourself. GitHub API request failed (HTTP 500): Server Error'])
  end

  it 'escapes a branch in the paths of the API' do
    responses['branches/fix%231/a'] = { 'protected' => false }
    rules('fix%231/a', 'pull_request')
    expect(messages(branches: %w[fix#1/a])).to match([start_with('fix#1/a requires pull_request.')])
  end

  it 'checks that a release through a pull request fits', :aggregate_failures do
    rules('main', 'pull_request')
    rules('release/v0.0.0-preflight', 'required_status_checks', parameters: { 'do_not_enforce_on_create' => true })
    expect(messages(:pull_request)).to eq([])
    rules('release/v0.0.0-preflight', 'creation')
    expect(messages(:pull_request)).to eq(['The rules of release/ branches require creation. Unless the release token bypasses that, ' \
                                           "they refuse the branch of the release pull request. #{tag_only}"])
    rules('main', 'required_signatures')
    responses['branches/1.x'] = { 'protected' => false }
    expect(messages(:pull_request, branches: %w[main 1.x])).to match([start_with('main requires required_signatures, which a release pull request does not satisfy.'), start_with('The rules of release/')])
    protect({})
    protection.replace(['404', { 'message' => 'Not Found' }])
    responses.delete_if { |path, _rules| path.start_with?('rules/') }
    expect(messages(:pull_request)).to eq(['main has branch protection, which needs admin access to read. Check that a pull request satisfies it.'])
  end

  it 'contacts nothing for a release that pushes only its tag', :aggregate_failures do
    expect(messages(:none)).to eq([])
    expect(api).not_to have_received(:get)
  end

  it 'reads each release branch, also when another one is missing', :aggregate_failures do
    responses['branches/1.x'] = { 'protected' => false }
    rules('main', 'pull_request')
    rules('1.x', 'update')
    expect(messages(branches: %w[main 1.x])).to match([start_with('main requires'), start_with('1.x requires')])
    expect(api).not_to have_received(:get).with('')
    expect(messages(branches: %w[2.x main])).to match(['Could not read the rules of 2.x, so check them yourself. GitHub has no branches/2.x, or the token cannot read it.', start_with('main requires')])
    responses.delete('')
    expect { messages }.to raise_error(RuntimeError, /such repository/)
  end
end
