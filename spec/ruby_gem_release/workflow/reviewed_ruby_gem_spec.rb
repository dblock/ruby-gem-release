# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/reviewed_ruby_gem'
require 'ruby-gem-release/changelog/notes'
require 'ruby-gem-release/package/collection'

RSpec.describe RubyGemRelease::Workflow::ReviewedRubyGem do
  let(:values) do
    {
      'SOURCE_REF' => 'refs/heads/7-2-stable', 'SOURCE_COMMIT' => 'a' * 40,
      'RELEASE_VERSION' => '1.2.3', 'GEMSPEC_VERSION' => '1.2.3', 'RELEASE_DATE' => '2026-11-07', 'INPUT_VERSION' => ''
    }
  end
  let(:objects) do
    {
      package: instance_double(RubyGemRelease::Package::RubyGem, built?: false, build!: 'release.gem'),
      publisher: instance_double(RubyGemRelease::Publisher::RubyGems, authenticate!: nil, publish!: nil, verify_visible!: nil),
      git: instance_spy(RubyGemRelease::SourceControl::ReviewedGit, head: 'a' * 40, verify!: nil, preserve!: nil),
      host: instance_double(RubyGemRelease::ReleaseHost::GitHub, publish!: nil),
      notes: instance_double(RubyGemRelease::Changelog::Notes, read: '- Reviewed change.')
    }
  end
  let(:workflow) do
    described_class.new(branches: ['7-2-stable'], provider: RubyGemRelease::ExecutionProvider.new(environment: values), **objects)
  end

  around do |example|
    application = Rake.application
    Rake.application = Rake::Application.new
    example.run
  ensure
    Rake.application = application
  end

  it 'publishes verified notes and makes the preparation and bump phases read-only' do
    workflow.install_tasks
    %w[validate prepare workflow:preserve publish bump].each { |phase| Rake::Task["release:#{phase}"].invoke }
    expect(objects.fetch(:package)).to have_received(:build!).twice
    expect(objects.fetch(:git)).to have_received(:preserve!).twice
    expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(notes: '- Reviewed change.'), package: objects.fetch(:package))
    expect(objects.fetch(:publisher)).to have_received(:verify_visible!).with(have_attributes(version: '1.2.3'), package: objects.fetch(:package))
  end

  context 'with preflight on GitHub Actions' do
    let(:provider) do
      RubyGemRelease::ExecutionProvider::GitHub.new(environment: values.merge('GITHUB_ACTIONS' => 'true', 'DEFAULT_BRANCH' => 'main', 'GITHUB_REPOSITORY' => 'owner/example'))
    end

    before do
      rules = [{ 'type' => 'pull_request', 'ruleset_source' => 'owner/example', 'ruleset_id' => 1 }]
      api = instance_double(RubyGemRelease::GitHubAPI)
      allow(api).to receive(:get) { |path| rules if path.start_with?('rules/branches/') }
      allow(RubyGemRelease::GitHubAPI).to receive(:new).and_return(api)
      allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_return('')
      allow(objects.fetch(:publisher)).to receive(:authentication).and_return('none')
    end

    def preflight(**)
      described_class.new(branches: ['7-2-stable'], provider: provider, **objects, **).install_tasks
      Rake::Task['release:workflow:preflight'].invoke
    end

    it 'checks access to create the GitHub Release, but no push to the branch and no rules' do
      expect { preflight(host: RubyGemRelease::ReleaseHost::GitHub.new(repository: 'owner/example')) }.to output(/^Verified GitHub access to create the GitHub Release$/).to_stdout
      expect(RubyGemRelease::SourceControl::Git).to have_received(:command).with('push', '--dry-run', '--porcelain', 'origin', 'HEAD:refs/tags/v0.0.0-preflight').once
    end

    it 'names the missing permission' do
      allow(RubyGemRelease::SourceControl::Git).to receive(:command).and_raise(RuntimeError, 'Git command failed: Permission denied (403)')
      expect { preflight(host: RubyGemRelease::ReleaseHost::GitHub.new(repository: 'owner/example')) }
        .to raise_error(/GitHub token cannot create the GitHub Release; grant contents: write/).and output.to_stdout
    end

    it 'needs no write access without a GitHub Release' do
      expect { preflight(host: nil) }.to output(/^Skipped GitHub permissions: this release pushes nothing and creates no GitHub Release$/).to_stdout
      expect(RubyGemRelease::SourceControl::Git).not_to have_received(:command).with('push', any_args)
    end
  end

  it 'builds assets from the reviewed commit before preserving it and attaches them' do
    assets = instance_double(RubyGemRelease::Assets, package_command: ['make'], build!: nil, artifacts: [])
    allow(objects.fetch(:package)).to receive(:artifact).and_return('example-1.2.3.gem')
    allow(Gem::Package).to receive(:new).with('example-1.2.3.gem').and_return(instance_double(Gem::Package, spec: Gem::Specification.new('example', '1.2.3')))
    described_class.new(branches: ['7-2-stable'], provider: RubyGemRelease::ExecutionProvider.new(environment: values), assets: assets, **objects).install_tasks
    %w[workflow:preserve publish].each { |phase| Rake::Task["release:#{phase}"].invoke }
    expect(assets).to have_received(:build!).with(anything, name: 'example', reserved: ['example-1.2.3.gem']).twice
    expect(objects.fetch(:host)).to have_received(:publish!).with(anything, package: objects.fetch(:package), assets: assets)
  end

  it 'checks container images before preserving the release and publishes them after the hosted release' do
    events = []
    containers = instance_double(RubyGemRelease::ContainerPublisher)
    allow(RubyGemRelease::ContainerPublisher).to receive(:new).and_return(containers)
    allow(containers).to receive(:check!) { events << :check }
    allow(containers).to receive(:publish!) { events << :containers }
    allow(objects.fetch(:git)).to receive(:preserve!) { events << :preserve }
    allow(objects.fetch(:host)).to receive(:publish!) { events << :hosted }
    allow(objects.fetch(:package)).to receive(:artifact).and_return('example-1.2.3.gem')
    allow(Gem::Package).to receive(:new).and_return(instance_double(Gem::Package, spec: Gem::Specification.new('example', '1.2.3')))
    assets = instance_double(RubyGemRelease::Assets, package_command: ['make'], build!: nil, artifacts: [])
    described_class.new(branches: ['7-2-stable'], provider: RubyGemRelease::ExecutionProvider.new(environment: values), assets: assets, containers: [:one], **objects).install_tasks
    %w[workflow:preserve publish].each { |phase| Rake::Task["release:#{phase}"].invoke }
    expect(events).to eq(%i[check preserve check preserve hosted containers])
  end

  it 'lists every member of a package collection and the assets as attestation subjects' do
    collection = instance_double(RubyGemRelease::Package::Collection, artifacts: %w[java/example-1.2.3-java.gem example-1.2.3.gem])
    assets = instance_double(RubyGemRelease::Assets, package_command: ['make'], build!: nil, artifacts: %w[example.tar.gz example-1.2.3.assets.json])
    workflow = described_class.new(branches: ['7-2-stable'], provider: RubyGemRelease::ExecutionProvider.new(environment: values), **objects, package: collection, assets: assets)
    expect(workflow.attestation_subjects(have_attributes(version: '1.2.3'))).to eq(%w[java/example-1.2.3-java.gem example-1.2.3.gem example.tar.gz example-1.2.3.assets.json])
  end

  it 'attests its images, and publishes nothing when one changed or the attestation is missing', :aggregate_failures do
    Dir.mktmpdir do |data|
      gem = File.join(data, 'example-1.2.3.gem').tap { |path| File.write(path, 'gem') }
      digests = { 'ghcr.io/acme/widget' => 'a' * 64 }
      containers = instance_double(RubyGemRelease::ContainerPublisher, check!: nil, publish!: nil)
      allow(containers).to receive(:digests) { digests }
      allow(RubyGemRelease::ContainerPublisher).to receive(:new).and_return(containers)
      assets = instance_double(RubyGemRelease::Assets, package_command: ['make'], build!: nil, artifacts: [])
      allow(objects.fetch(:package)).to receive(:artifact).and_return(gem)
      allow(Gem::Package).to receive(:new).and_return(instance_double(Gem::Package, spec: Gem::Specification.new('example', '1.2.3')))
      values.update('RELEASE_DATA_DIR' => data, 'INPUT_ATTESTATIONS' => 'build-provenance')
      described_class.new(branches: ['7-2-stable'], provider: RubyGemRelease::ExecutionProvider.new(environment: values), assets: assets, containers: [:one], **objects).install_tasks
      expect { Rake::Task['release:workflow:attestation_subjects'].invoke }.to output(%r{subjects \(2\):.*ghcr.io/acme/widget sha256:a{64}}m).to_stdout
      expect { Rake::Task['release:publish'].invoke }.to raise_error(/asks for build-provenance, but/)
      Rake::Task['release:publish'].reenable
      values['RELEASE_ATTESTATIONS'] = 'build-provenance'
      digests['ghcr.io/acme/widget'] = 'b' * 64
      expect { Rake::Task['release:publish'].invoke }.to raise_error(%r{subjects: ghcr.io/acme/widget\. Nothing was published\.\z})
      expect(objects.fetch(:publisher)).not_to have_received(:publish!)
      expect(containers).not_to have_received(:publish!)
    end
  end

  it 'retains and attests the SBOM of a package collection, and hosts it without other assets', :aggregate_failures do
    Dir.mktmpdir do |data|
      gems = %w[example-1.2.3.gem example-1.2.3-java.gem].map { |name| File.join(data, name).tap { |path| File.write(path, name) } }
      collection = instance_double(RubyGemRelease::Package::Collection, artifacts: gems, build!: gems, built?: false)
      sbom = instance_double(RubyGemRelease::Sbom, build!: nil, generated?: false, name: 'example.spdx.json')
      path = File.join(data, 'example.spdx.json').tap { |file| File.write(file, '{}') }
      allow(sbom).to receive_messages(artifacts: [path], retained: path)
      allow(RubyGemRelease::Sbom).to receive(:new).with('pkg/example.spdx.json', directory: data).and_return(sbom)
      allow(Gem::Package).to receive(:new).and_return(instance_double(Gem::Package, spec: Gem::Specification.new('example', '1.2.3')))
      values.update('RELEASE_DATA_DIR' => data, 'INPUT_ATTESTATIONS' => 'sbom')
      described_class.new(branches: ['7-2-stable'], provider: RubyGemRelease::ExecutionProvider.new(environment: values), sbom: 'pkg/example.spdx.json', **objects, package: collection).install_tasks
      Rake::Task['release:workflow:preserve'].invoke
      expect(sbom).to have_received(:build!).with(anything, name: 'example', reserved: gems.map { |gem| File.basename(gem) })
      expect { Rake::Task['release:workflow:attestation_subjects'].invoke }.to output(/subjects \(3\):.*example-1.2.3-java.gem.*example.spdx.json/m).to_stdout
      expect(File.read(File.join(data, 'release-attestation-sbom.json'))).to eq('{}')
      expect { Rake::Task['release:publish'].invoke }.to raise_error(/asks for sbom, but.*Nothing was published\./)
      expect(objects.fetch(:publisher)).not_to have_received(:publish!)
      Rake::Task['release:publish'].reenable
      values['RELEASE_ATTESTATIONS'] = ' sbom'
      expect { Rake::Task['release:publish'].invoke }.to output(/Publishing 3 files with SBOM attestation\./).to_stdout
      expect(objects.fetch(:host)).to have_received(:publish!).with(anything, package: collection, assets: sbom)
    end
  end

  it 'publishes a signed prerelease tag without bumping' do
    values.update('RELEASE_VERSION' => '1.3.0.rc1', 'GEMSPEC_VERSION' => '1.3.0.rc1')
    workflow.install_tasks
    %w[validate prepare workflow:preserve publish bump].each { |phase| Rake::Task["release:#{phase}"].invoke }
    expect(objects.fetch(:git)).to have_received(:verify!).with(have_attributes(version: '1.3.0.rc1'), expected: 'a' * 40).at_least(:once)
    expect(objects.fetch(:publisher)).to have_received(:publish!).with(have_attributes(version: '1.3.0.rc1'), package: objects.fetch(:package))
    expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(version: '1.3.0.rc1'), package: objects.fetch(:package))
  end

  it 'downloads on the reviewed commit before building the package' do
    events = []
    download = instance_double(RubyGemRelease::Downloads)
    allow(download).to receive(:fetch!) { events << :download }
    allow(objects.fetch(:package)).to receive(:build!) { events << :build }
    described_class.new(branches: ['7-2-stable'], provider: RubyGemRelease::ExecutionProvider.new(environment: values), download: download, **objects).install_tasks
    Rake::Task['release:workflow:preserve'].invoke
    expect(events).to eq(%i[download build])
  end

  it 'rejects invalid notes before building or publishing any package' do
    allow(objects.fetch(:notes)).to receive(:read).and_return(' ')
    workflow.install_tasks
    expect { Rake::Task['release:validate'].invoke }.to raise_error(ArgumentError, /nonempty string/)
    expect(objects.fetch(:package)).not_to have_received(:build!)
    expect(objects.fetch(:publisher)).not_to have_received(:publish!)
  end

  it 'does not publish when package construction changes the verified source' do
    allow(objects.fetch(:git)).to receive(:preserve!).and_raise('Source changed during build')
    workflow.install_tasks
    expect { Rake::Task['release:publish'].invoke }.to raise_error(/Source changed during build/)
    expect(objects.fetch(:publisher)).not_to have_received(:publish!)
    expect(objects.fetch(:host)).not_to have_received(:publish!)
  end

  it 'composes the shared lifecycle without inheriting the editing workflow or its version and changelog options', :aggregate_failures do
    expect(described_class.ancestors).to include(RubyGemRelease::Workflow::Lifecycle)
    expect(described_class.superclass).to eq(Object)
    expect(workflow).not_to respond_to(:version)
    expect(workflow).not_to respond_to(:changelog)
    expect { described_class.new(branches: ['7-2-stable'], version: Object.new, **objects) }.to raise_error(ArgumentError, /unknown keyword: :version/)
  end

  it 'runs lifecycle hooks for the stages it executes' do
    events = []
    workflow.before(:validate) { |ctx| events << [ctx.stage, ctx.hook] }
    workflow.after(:build) { |ctx| events << [ctx.stage, ctx.hook] }
    workflow.install_tasks
    %w[validate workflow:preserve].each { |phase| Rake::Task["release:#{phase}"].invoke }
    expect(events).to eq([%i[validate before], %i[build after]])
  end
end
