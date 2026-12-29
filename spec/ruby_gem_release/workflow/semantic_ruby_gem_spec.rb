# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/semantic_ruby_gem'
require 'ruby-gem-release/changelog/github_release_notes'

RSpec.describe RubyGemRelease::Workflow::SemanticRubyGem do
  let(:values) do
    { 'INPUT_VERSION' => '', 'SOURCE_COMMIT' => 'a' * 40, 'GEMSPEC_VERSION' => '9.9.9',
      'RELEASE_VERSION' => '1.3.0', 'RELEASE_DATE' => '2026-11-09' }
  end
  let(:provider) { RubyGemRelease::ExecutionProvider.new(environment: values) }
  let(:components) do
    {
      version: instance_double(RubyGemRelease::Version::RubyConstant, read: '1.3.0', set!: nil, increment!: '1.3.1', next_version: '1.3.1'),
      git: instance_double(RubyGemRelease::SourceControl::Git, commit!: nil, tag!: nil, push!: nil, commit_next!: nil),
      package: instance_double(RubyGemRelease::Package::RubyGem, build!: nil, built?: false),
      publisher: instance_double(RubyGemRelease::Publisher, authenticate!: nil, publish!: nil),
      changelog: instance_double(RubyGemRelease::Changelog::Generated, release!: nil, next!: nil)
    }
  end
  let(:semantic) { instance_double(RubyGemRelease::SemanticRelease, analyze: decision) }
  let(:decision) do
    RubyGemRelease::SemanticRelease::Decision.new(head: 'a' * 40, last_release: { 'tag' => 'v1.2.3', 'version' => '1.2.3', 'commit' => 'b' * 40 },
                                                  commits: [], release_type: 'minor', version: '1.3.0', notes: 'Generated notes.')
  end

  around do |example|
    original = Rake.application
    Rake.application = Rake::Application.new
    example.run
  ensure
    Rake.application = original
  end

  before do
    allow(components.fetch(:git)).to receive(:stage_changes!).and_yield
  end

  def install(**options)
    workflow = described_class.new(**components, semantic_release: semantic, provider: provider, host: nil, **options)
    yield workflow if block_given?
    workflow.install_tasks
  end

  def invoke(*tasks)
    tasks.each { |task| Rake::Task["release:#{task}"].invoke }
  end

  it 'analyzes once, sets the selected version rather than the development version, and defaults to no bump' do
    received = nil
    install(success: ->(ctx) { received = ctx })
    invoke('validate')
    Rake::Task['release:validate'].reenable
    invoke('validate', 'prepare', 'publish', 'bump', 'success')
    expect(semantic).to have_received(:analyze).once
    expect(components.fetch(:version)).to have_received(:set!).with('1.3.0')
    expect(components.fetch(:changelog)).to have_received(:release!).with(have_attributes(version: '1.3.0', gemspec_version: '9.9.9', notes: decision.notes))
    expect(components.fetch(:version)).not_to have_received(:increment!)
    expect(components.fetch(:git)).not_to have_received(:commit_next!)
    expect(received).to have_attributes(analysis: have_attributes(version: '1.3.0'), release: have_attributes(version: '1.3.0', gemspec_version: '9.9.9', next_version: nil))
  end

  it 'tells the environment about its SBOM, so that capture accepts the sbom kind', :aggregate_failures do
    allow(RubyGemRelease::Workflow::Environment).to receive(:new).and_call_original
    workflow = described_class.new(**components, provider: provider, host: RubyGemRelease::ReleaseHost::GitHub.new, sbom: 'pkg/example.spdx.json')
    workflow.environment
    expect(workflow.sbom.name).to eq('example.spdx.json')
    expect(RubyGemRelease::Workflow::Environment).to have_received(:new).with(hash_including(sbom: workflow.sbom))
  end

  it 'refuses an analyzed version that is not higher than the releases before any edit', :aggregate_failures do
    allow(components.fetch(:git)).to receive(:check_newer_version!).with('1.3.0').and_raise(ArgumentError, 'version 1.3.0 is not higher than 2.0.0.rc1')
    install
    expect { invoke('validate') }.to raise_error(ArgumentError, /not higher/)
    expect(components.fetch(:version)).not_to have_received(:set!)
    expect(components.fetch(:git)).not_to have_received(:commit!)
  end

  it 'analyzes before preparing, so validation can follow the edits', :aggregate_failures do
    install
    invoke('prepare', 'validate')
    expect(semantic).to have_received(:analyze).once
    expect(components.fetch(:version)).to have_received(:set!).with('1.3.0')
  end

  it 'releases only to GitHub with destinations: [:github]', :aggregate_failures do
    hosting = instance_double(RubyGemRelease::ReleaseHost::GitHub, publish!: nil)
    install(destinations: [:github], host: hosting)
    invoke('validate', 'prepare', 'publish')
    expect(hosting).to have_received(:publish!)
    expect(components.fetch(:publisher)).not_to have_received(:authenticate!)
    expect(components.fetch(:publisher)).not_to have_received(:publish!)
  end

  it 'bumps the part next_version: names, as a Symbol or String' do
    install(next_version: 'minor')
    invoke('validate', 'prepare', 'publish', 'bump')
    expect(components.fetch(:version)).to have_received(:increment!).with(from: '1.3.0', part: :minor)
  end

  it 'optionally bumps and records the next development version without replacing analysis' do
    received = nil
    prepared = nil
    install(next_version: :patch, success: ->(ctx) { received = ctx }) do |workflow|
      workflow.after(:next) { |ctx| prepared = ctx }
    end
    invoke('validate', 'prepare', 'publish', 'bump', 'success')
    expect(components.fetch(:version)).to have_received(:increment!)
    expect(received.release.next_version).to eq('1.3.1')
    expect(received.analysis.to_h).to eq(decision.to_h)
    expect(prepared).to have_attributes(analysis: decision, release: have_attributes(next_version: '1.3.1'))
  end

  it 'rejects a no-release decision without consulting handwritten notes or invoking downstream operations' do
    skipped = RubyGemRelease::SemanticRelease::Decision.new(head: 'a' * 40, last_release: nil, commits: [], release_type: nil, version: nil, notes: nil)
    allow(semantic).to receive(:analyze).and_return(skipped)
    install
    expect { invoke('validate') }.to raise_error(ArgumentError, /Nothing to release/)
    Rake::Task['release:validate'].reenable
    expect { invoke('validate') }.to raise_error(ArgumentError, /Nothing to release/)
    expect(semantic).to have_received(:analyze).once
    %w[prepare publish bump success].each do |task|
      expect { invoke(task) }.to raise_error(ArgumentError, /semantic/)
    end
    expect(components.fetch(:publisher)).not_to have_received(:authenticate!)
    expect(components.fetch(:version)).not_to have_received(:set!)
    expect(components.fetch(:package)).not_to have_received(:build!)
    expect(components.fetch(:version)).not_to have_received(:increment!)
  end

  it 'rejects selected-version, initial-commit, and explicit-input changes before publication or authentication' do
    install
    invoke('validate')
    [
      ['RELEASE_VERSION', '1.3.1', /differs/],
      ['SOURCE_COMMIT', 'c' * 40, /another commit/],
      ['INPUT_VERSION', '2.0.0', /explicit version changed/]
    ].each do |key, changed, message|
      original = values[key]
      values[key] = changed
      Rake::Task['release:publish'].reenable
      expect { invoke('publish') }.to raise_error(ArgumentError, message)
      values[key] = original
    end
    expect(components.fetch(:publisher)).not_to have_received(:authenticate!)
  end

  it 'preserves failure callbacks when state is corrupted' do
    received = nil
    install(failure: ->(failure) { received = failure })
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'state.json')
      File.write(path, '{')
      values['RELEASE_STATE_FILE'] = path
      invoke('failure')
      expect(received.context.analysis).to be_nil
      expect(received.context.release).to have_attributes(version: '1.3.0')
    end
  end

  it 'supports disabling changelog updates and rejects invalid next_version: values' do
    install(changelog: nil)
    invoke('validate', 'prepare')
    expect(components.fetch(:version)).to have_received(:set!).with('1.3.0')
    expect(components.fetch(:changelog)).not_to have_received(:release!)
    [:build, true, ''].each do |next_version|
      expect { described_class.new(version: components.fetch(:version), next_version: next_version) }.to raise_error(ArgumentError, 'next_version must be nil, :patch, :minor, or :major')
    end
  end

  it 'rejects a prerelease development version or selected version before analysis', :aggregate_failures do
    [{ 'GEMSPEC_VERSION' => '1.3.0.rc1' }, { 'INPUT_VERSION' => '1.3.0.beta.1' }].each do |changes|
      Rake.application = Rake::Application.new
      described_class.new(**components, semantic_release: semantic, provider: RubyGemRelease::ExecutionProvider.new(environment: values.merge(changes)), host: nil).install_tasks
      expect { invoke('validate') }.to raise_error(ArgumentError, /semantic releases do not support prerelease versions such as #{Regexp.escape(changes.values.first)}/)
    end
    expect(semantic).not_to have_received(:analyze)
  end

  it 'rejects release branches, because versions come from default-branch history' do
    expect { described_class.new(version: components.fetch(:version), branches: ['1-2-stable']) }
      .to raise_error(ArgumentError, 'semantic releases run only from the default branch and do not accept branches')
  end

  it 'rejects release notes generators, because semantic releases generate their own notes' do
    notes = RubyGemRelease::Changelog::GitHubReleaseNotes.new(repository: 'owner/example')
    expect { described_class.new(version: components.fetch(:version), changelog: notes) }
      .to raise_error(ArgumentError, 'semantic releases generate their own notes and do not accept a release notes generator')
  end

  it 'exposes the selected decision after validation and shares preparation hooks without enabling development bumps' do
    received = []
    workflow = described_class.new(**components, semantic_release: semantic, provider: provider, host: nil)
    %i[validate prepare next commit_next push_next].each do |stage|
      workflow.after(stage) { |ctx| received << ctx }
    end
    workflow.install_tasks
    invoke('validate', 'prepare', 'publish', 'bump')
    expect(received.map(&:stage)).to eq(%i[validate prepare])
    expect(received).to all(have_attributes(analysis: decision, release: have_attributes(version: '1.3.0', notes: 'Generated notes.')))
    expect(semantic).to have_received(:analyze).once
  end

  it 'needs a host that can open pull requests with branch_updates: :pull_request' do
    host = Class.new { def publish!(*); end }.new
    expect { described_class.new(**components.except(:git), semantic_release: semantic, provider: provider, host: host, branch_updates: :pull_request) }
      .to raise_error(ArgumentError, 'branch_updates: :pull_request needs a host: that implements pull_requests and open_pull_request!')
  end

  it 'refuses a changelog with tag_updates: :none', :aggregate_failures do
    options = { **components.except(:git, :changelog), semantic_release: semantic, provider: provider, host: nil, branch_updates: :none, tag_updates: :none }
    expect { described_class.new(**options) }
      .to raise_error(ArgumentError, 'tag_updates: :none releases the source commit as it is, so a semantic release needs changelog: nil, or changelog-format "disabled" in rgr.json')
    expect { described_class.new(**options, changelog: nil) }.not_to raise_error
  end
end
