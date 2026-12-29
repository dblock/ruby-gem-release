# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/semantic_ruby_gem'
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/workflow/reviewed_ruby_gem'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/version/references'
require 'ruby-gem-release/rspec'
require 'tmpdir'

RSpec.describe RubyGemRelease::Workflow::RubyGem do
  let(:events) { [] }
  let(:version) { instance_double(RubyGemRelease::Version::RubyConstant) }
  let(:objects) do
    {
      changelog: instance_double(RubyGemRelease::Changelog::KeepAChangelog),
      package: instance_double(RubyGemRelease::Package::RubyGem, built?: false),
      publisher: instance_double(RubyGemRelease::Publisher::RubyGems),
      git: instance_double(RubyGemRelease::SourceControl::Git),
      host: instance_double(RubyGemRelease::ReleaseHost::GitHub)
    }
  end

  around do |example|
    application = Rake.application
    environment = ENV.to_h
    Rake.application = Rake::Application.new
    ENV.update('RELEASE_VERSION' => '2.0.0', 'GEMSPEC_VERSION' => '1.2.3', 'RELEASE_DATE' => '2026-11-07', 'INPUT_VERSION' => '')
    ENV.delete('GITHUB_OUTPUT')
    %w[RELEASE_STATE_FILE RELEASE_STEP_ID RELEASE_STEPS_JSON RELEASE_DATA_DIR GEMSPEC_PATH GITHUB_ACTIONS].each { |key| ENV.delete(key) }
    example.run
  ensure
    Rake.application = application
    ENV.replace(environment)
  end

  before do
    allow(version).to receive(:read) do
      events << :read
      '2.0.0'
    end
    allow(version).to receive(:increment!) do
      events << :increment
      '2.0.1'
    end
    allow(version).to receive(:set!)
    record_operations(:changelog, %i[release! next!])
    allow(objects.fetch(:changelog)).to receive_messages(pending?: true, released?: false)
    record_operations(:package, [:build!])
    record_operations(:publisher, %i[authenticate! publish! verify_visible!])
    allow(objects.fetch(:publisher)).to receive(:authentication).and_return('rubygems')
    record_operations(:git, %i[commit! tag! push! commit_next!])
    allow(objects.fetch(:git)).to receive(:stage_changes!).and_yield
    allow(objects.fetch(:git)).to receive(:check_newer_version!)
    record_operations(:host, [:publish!])
    allow(RubyGemRelease::Package::RubyGem).to receive(:new).and_return(objects.fetch(:package))
    allow(RubyGemRelease::Publisher::RubyGems).to receive(:new).and_return(objects.fetch(:publisher))
    allow(RubyGemRelease::SourceControl::Git).to receive(:new).and_return(objects.fetch(:git))
    allow(RubyGemRelease::ReleaseHost::GitHub).to receive(:new).and_return(objects.fetch(:host))
  end

  def record_operations(object, methods)
    methods.each do |method|
      allow(objects.fetch(object)).to receive(method) { events << [object, method] }
    end
  end

  def install(**overrides)
    described_class.new(version: version, changelog: objects.fetch(:changelog), **overrides).install_tasks
  end

  context 'with branch_updates: :none' do
    let(:git) { objects.fetch(:git) }

    before { allow(git).to receive_messages(branch_updates: :none, stage_release!: nil) }

    it 'makes Git and the GitHub Release follow the setting, and prepares no next version', :aggregate_failures do
      allow(objects.fetch(:changelog)).to receive(:released?).with('2.0.0').and_return(true)
      install(branch_updates: :none)
      expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(branch_updates: :none))
      expect(RubyGemRelease::ReleaseHost::GitHub).to have_received(:new).with(latest: :highest)
      expect { Rake::Task['release:bump'].invoke }.to output(/The release pushes only its tag, so there is no next development iteration\./).to_stdout
      expect(events).not_to include(:increment, :commit_next!)
    end

    it 'also keeps a higher latest release with :pull_request' do
      allow(git).to receive(:branch_updates).and_return(:pull_request)
      host = instance_double(RubyGemRelease::ReleaseHost::GitHub, pull_requests: [], open_pull_request!: nil)
      allow(RubyGemRelease::ReleaseHost::GitHub).to receive(:new).and_return(host)
      install(branch_updates: :pull_request)
      expect(RubyGemRelease::ReleaseHost::GitHub).to have_received(:new).with(latest: :highest)
    end

    it 'stops before any edit without the dated changelog section' do
      install(branch_updates: :none)
      expect { Rake::Task['release:prepare'].invoke }.to raise_error(ArgumentError, /has no dated section for 1\.2\.3/)
      expect(git).not_to have_received(:stage_release!)
    end

    it 'needs no dated section without a changelog' do
      expect(described_class.new(version: version, branch_updates: :none, changelog: nil).dated_changelog).to be_nil
    end

    it 'refuses unknown settings, a next version, and a Git object with another setting', :aggregate_failures do
      expect { install(branch_updates: 'none') }.to raise_error(ArgumentError, 'branch_updates must be :push, :pull_request, or :none')
      expect { install(branch_updates: :none, next_version: :patch) }.to raise_error(ArgumentError, 'next_version must be nil with branch_updates: :none, because the branch does not change')
      expect { install(branch_updates: :none, next_version: nil) }.not_to raise_error
      allow(git).to receive(:branch_updates).and_return(:push)
      expect { install(branch_updates: :none, git: git) }.to raise_error(ArgumentError, 'branch_updates: :none needs a git: object with the same branch_updates, but it has :push')
    end
  end

  context 'with tag_updates: :none' do
    let(:git) { objects.fetch(:git) }

    before { allow(git).to receive_messages(branch_updates: :none, tag_updates: :none, stage_release!: nil) }

    it 'makes Git follow the setting', :aggregate_failures do
      workflow = described_class.new(version: version, changelog: nil, branch_updates: :none, tag_updates: :none)
      expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(hash_including(branch_updates: :none, tag_updates: :none))
      expect(workflow.tag_updates).to eq(:none)
    end

    it 'refuses unknown settings, a branch that changes, and a Git object with another setting', :aggregate_failures do
      expect { install(tag_updates: 'none') }.to raise_error(ArgumentError, 'tag_updates must be :commit or :none')
      expect { install(tag_updates: :none) }.to raise_error(ArgumentError, 'tag_updates: :none releases the source commit as it is, so branch_updates must be :none')
      allow(git).to receive(:tag_updates).and_return(:commit)
      expect { install(branch_updates: :none, tag_updates: :none, git: git) }
        .to raise_error(ArgumentError, 'tag_updates: :none needs a git: object with the same tag_updates, but it has :commit')
    end
  end

  it 'restores the release files when a task fails, and keeps its error if restoring fails too', :aggregate_failures do
    allow(objects.fetch(:git)).to receive(:restore_release!).and_raise('no index')
    install(validate: ->(_context) { raise 'invalid' })
    expect { Rake::Task['release:validate'].invoke }.to raise_error('invalid').and output(/Restoring the release files failed. no index/).to_stderr

    allow(objects.fetch(:git)).to receive(:restore_release!)
    Rake::Task['release:workflow:restore'].invoke
    expect(objects.fetch(:git)).to have_received(:restore_release!).twice
  end

  def run_callbacks
    %w[validate prepare publish bump].each { |phase| Rake::Task["release:#{phase}"].invoke }
  end

  context 'with floating tags' do
    before do
      allow(objects.fetch(:git)).to receive(:floating_tags!) do
        events << %i[git floating_tags!]
        %w[v2 v2.0]
      end
    end

    it 'moves them after the hosted release and before registry verification', :aggregate_failures do
      workflow = described_class.new(version: version, changelog: objects.fetch(:changelog), floating_tags: %i[major minor])
      workflow.before(:floating_tags) { events << :hook }
      workflow.install_tasks
      expect { run_callbacks }.to output(/Floating tags at v2\.0\.0: v2, v2\.0\./).to_stdout
      expect(objects.fetch(:git)).to have_received(:floating_tags!).with('2.0.0', %i[major minor])
      order = [%i[host publish!], :hook, %i[git floating_tags!], %i[publisher verify_visible!]]
      expect(events.select { |event| order.include?(event) }).to eq(order)
    end

    it 'does not move them for a prerelease', :aggregate_failures do
      ENV.update('RELEASE_VERSION' => '2.0.0.rc1')
      install(floating_tags: %i[major])
      expect { Rake::Task['release:publish'].invoke }.to output(/not moved for the 2\.0\.0\.rc1 prerelease/).to_stdout
      expect(objects.fetch(:git)).not_to have_received(:floating_tags!)
    end

    it 'leaves them alone by default' do
      install
      run_callbacks
      expect(objects.fetch(:git)).not_to have_received(:floating_tags!)
    end

    it 'rejects invalid kinds and a git object that cannot move them', :aggregate_failures do
      expect { install(floating_tags: true) }.to raise_error(ArgumentError, /floating_tags must be a nonempty list/)
      expect { install(floating_tags: %i[major], git: Object.new) }.to raise_error(ArgumentError, /implements floating_tags!/)
    end

    it 'is accepted by the semantic workflow and rejected by the reviewed workflow', :aggregate_failures do
      semantic = RubyGemRelease::Workflow::SemanticRubyGem.new(version: version, floating_tags: %i[minor])
      expect(semantic.floating_tags).to eq(%i[minor])
      expect { RubyGemRelease::Workflow::ReviewedRubyGem.new(package: objects.fetch(:package), branches: ['main'], floating_tags: %i[minor]) }
        .to raise_error(ArgumentError, /unknown keyword: :floating_tags/)
    end
  end

  context 'with version and release references' do
    around do |example|
      Dir.mktmpdir { |directory| Dir.chdir(directory) { example.run } }
    end

    before do
      File.write('example.podspec', "s.version = '1.2.3'\n")
      File.write('README.md', "gem 'example', '~> 1.2.3'\n")
    end

    let(:references) do
      { version_references: { 'example.podspec' => [/s\.version = '(?<version>[^']+)'/] }, release_references: { 'README.md' => [/'~> (?<version>[^']+)'/] } }
    end

    it 'sets both to the release version in the release commit and only version references to the next version', :aggregate_failures do
      install(**references)
      Rake::Task['release:prepare'].invoke
      expect(File.read('example.podspec')).to eq("s.version = '2.0.0'\n")
      expect(File.read('README.md')).to eq("gem 'example', '~> 2.0.0'\n")
      %w[publish bump].each { |phase| Rake::Task["release:#{phase}"].invoke }
      expect(File.read('example.podspec')).to eq("s.version = '2.0.1'\n")
      expect(File.read('README.md')).to eq("gem 'example', '~> 2.0.0'\n")
    end

    it 'leaves release references at the latest release for a prerelease', :aggregate_failures do
      allow(version).to receive(:read).and_return('2.0.0.rc1')
      ENV.update('RELEASE_VERSION' => '2.0.0.rc1', 'GEMSPEC_VERSION' => '2.0.0.rc1')
      install(**references)
      Rake::Task['release:prepare'].invoke
      expect(File.read('example.podspec')).to eq("s.version = '2.0.0.rc1'\n")
      expect(File.read('README.md')).to eq("gem 'example', '~> 1.2.3'\n")
    end

    it 'edits the files inside staged preparation' do
      allow(objects.fetch(:git)).to receive(:stage_changes!) do |&block|
        block.call
        events << File.read('README.md')
      end
      install(**references)
      Rake::Task['release:prepare'].invoke
      expect(events.last).to eq("gem 'example', '~> 2.0.0'\n")
    end

    it 'stops preparation when a reference matches nothing, naming its keyword' do
      File.write('README.md', "No version here.\n")
      install(**references)
      expect { Rake::Task['release:prepare'].invoke }.to raise_error(ArgumentError, /\Arelease_references pattern .* matches nothing in README.md\z/)
    end

    context 'with a workflow file' do
      before do
        FileUtils.mkdir_p(%w[.git .github/workflows])
        File.write('.github/workflows/release.yml', "uses: owner/example@v2.0.0\n")
      end

      let(:workflow_references) { { '.github/workflows/release.yml' => [/@v(?<version>[\d.]+)/] } }

      %i[push pull_request].each do |branch_updates|
        it "stops before publication when branch_updates is #{branch_updates}" do
          allow(objects.fetch(:git)).to receive(:branch_updates).and_return(branch_updates)
          pull_request = instance_double(RubyGemRelease::Workflow::ReleasePullRequest, check_merged!: nil)
          allow(RubyGemRelease::Workflow::ReleasePullRequest).to receive(:new).and_return(pull_request)
          install(release_references: workflow_references, branch_updates: branch_updates)
          expect { Rake::Task['release:prepare'].invoke }.to raise_error(ArgumentError, /release_references pattern .* cannot push/)
        end
      end

      it 'accepts a file that has the released version in a tag-only release' do
        allow(objects.fetch(:git)).to receive(:branch_updates).and_return(:none)
        allow(objects.fetch(:changelog)).to receive(:released?).and_return(true)
        install(release_references: workflow_references, branch_updates: :none)
        expect { Rake::Task['release:prepare'].invoke }.not_to raise_error
      end

      it 'stops for a version object whose next development commit would change the file', :aggregate_failures do
        wrapped = RubyGemRelease::Version::References.new(version: version, references: workflow_references)
        install(version: wrapped, next_version: nil)
        expect { Rake::Task['release:prepare'].invoke }.not_to raise_error
        Rake.application = Rake::Application.new
        install(version: wrapped)
        expect { Rake::Task['release:prepare'].invoke }.to raise_error(ArgumentError, /references pattern .* cannot push/)
      end
    end

    it 'accepts references in the semantic workflow and validates them there too', :aggregate_failures do
      expect { RubyGemRelease::Workflow::SemanticRubyGem.new(version: version, changelog: nil, **references) }.not_to raise_error
      expect { RubyGemRelease::Workflow::SemanticRubyGem.new(version: version, changelog: nil, release_references: { 'README.md' => [] }) }
        .to raise_error(ArgumentError, /release_references must map file paths/)
    end

    it 'accepts either kind alone and rejects malformed references at construction', :aggregate_failures do
      expect { install(release_references: references.fetch(:release_references)) }.not_to raise_error
      expect { described_class.new(version: version, changelog: nil, version_references: { 'README.md' => ['text'] }) }
        .to raise_error(ArgumentError, /version_references must map file paths/)
    end
  end

  it 'publishes the released changelog section as hosted release notes, read before any publication', :aggregate_failures do
    allow(objects.fetch(:changelog)).to receive(:notes).with('2.0.0') do
      events << %i[changelog notes]
      '- Released notes.'
    end
    install
    Rake::Task['release:publish'].invoke
    expect(events.index(%i[changelog notes])).to be < events.index(%i[publisher publish!])
    expect(objects.fetch(:publisher)).to have_received(:publish!).with(have_attributes(notes: nil), package: objects.fetch(:package))
    expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(version: '2.0.0', notes: '- Released notes.'), package: objects.fetch(:package))
  end

  it 'uses a single line as the release notes when the changelog is off' do
    described_class.new(version: version, changelog: nil).install_tasks
    Rake::Task['release:publish'].invoke
    expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(notes: 'Release 2.0.0.'), package: objects.fetch(:package))
  end

  it 'refuses a version that is not higher than the releases before any edit or publication', :aggregate_failures do
    allow(objects.fetch(:git)).to receive(:check_newer_version!).and_raise(ArgumentError, 'version 2.0.0 is not higher than 3.0.0')
    install
    %w[validate publish].each do |phase|
      expect { Rake::Task["release:#{phase}"].invoke }.to raise_error(ArgumentError, /not higher/)
    end
    expect(version).not_to have_received(:set!)
    expect(events).not_to include(%i[git commit!], %i[publisher publish!], %i[git push!])
  end

  it 'fails before publishing anything when the released changelog section cannot be read' do
    allow(objects.fetch(:changelog)).to receive(:notes).and_raise(ArgumentError, 'empty release notes in CHANGELOG.md')
    install
    expect { Rake::Task['release:publish'].invoke }.to raise_error(ArgumentError, /empty release notes/)
    expect(objects.fetch(:publisher)).not_to have_received(:publish!)
    expect(objects.fetch(:git)).not_to have_received(:commit!)
  end

  it 'keeps platform-generated notes for changelogs without readable notes and skips reading without hosting', :aggregate_failures do
    install
    Rake::Task['release:publish'].invoke
    expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(notes: nil), package: objects.fetch(:package))
    Rake.application = Rake::Application.new
    allow(objects.fetch(:changelog)).to receive(:notes)
    install(host: nil)
    Rake::Task['release:publish'].invoke
    expect(objects.fetch(:changelog)).not_to have_received(:notes)
  end

  it 'rejects empty pending notes without invoking release operations' do
    allow(objects.fetch(:changelog)).to receive(:pending?).and_return(false)
    install
    expect { Rake::Task['release:validate'].invoke }.to raise_error(ArgumentError, /Nothing to release/)
    expect(events).to be_empty
  end

  it 'preserves the exact release before publication or authentication' do
    install
    Rake::Task['release:workflow:preserve'].invoke
    expect(events).to eq([%i[git commit!], %i[package build!], %i[git tag!]])
  end

  context 'with release assets' do
    let(:assets) { instance_double(RubyGemRelease::Assets, package_command: ['make'], artifacts: []) }
    let(:gem_path) { File.join(Dir.mktmpdir, 'example-2.0.0.gem') }

    before do
      spec = Gem::Specification.new do |gem|
        gem.name = 'example'
        gem.version = '2.0.0'
        gem.authors = ['Fixture']
        gem.summary = 'Fixture'
        gem.files = []
      end
      Dir.chdir(File.dirname(gem_path)) { Gem::Package.build(spec) }
      allow(objects.fetch(:package)).to receive(:artifact).and_return(gem_path)
      allow(assets).to receive(:build!) { events << %i[assets build!] }
    end

    after { FileUtils.rm_rf(File.dirname(gem_path)) }

    it 'builds assets after the gem and before tagging, named for the gem, and passes them to hosting', :aggregate_failures do
      install(assets: assets)
      Rake::Task['release:workflow:preserve'].invoke
      expect(events).to eq([%i[git commit!], %i[package build!], %i[assets build!], %i[git tag!]])
      expect(assets).to have_received(:build!).with(have_attributes(version: '2.0.0'), name: 'example', reserved: ['example-2.0.0.gem'])
      Rake::Task['release:publish'].invoke
      expect(objects.fetch(:host)).to have_received(:publish!).with(anything, package: objects.fetch(:package), assets: assets)
    end

    it 'attests the gem, the assets, and the inventory, and publishes nothing when they changed after attestation', :aggregate_failures do
      Dir.mktmpdir do |data|
        asset = File.join(data, 'example.tar.gz').tap { |path| File.write(path, 'asset') }
        inventory = File.join(data, 'example-2.0.0.assets.json').tap { |path| File.write(path, '{}') }
        allow(assets).to receive(:artifacts).and_return([asset, inventory])
        ENV['RELEASE_DATA_DIR'] = data
        install(assets: assets)
        expect { Rake::Task['release:workflow:attestation_subjects'].invoke }.to output(/subjects \(3\)/).to_stdout
        names = File.readlines(File.join(data, 'release-attestation-subjects.txt')).map { |line| line.split.last }
        expect(names).to eq(%w[example-2.0.0.gem example.tar.gz example-2.0.0.assets.json])
        ENV['RELEASE_ATTESTATIONS'] = 'build-provenance'
        expect { Rake::Task['release:publish'].invoke }.to output(/Publishing 3 files with build provenance attestation\./).to_stdout
        Rake::Task['release:publish'].reenable
        events.clear
        File.write(asset, 'rebuilt')
        expect { Rake::Task['release:publish'].invoke }.to raise_error(RuntimeError, /differs from the attested subjects: example.tar.gz\. Nothing was published\.\z/)
        expect(events).to eq([%i[publisher authenticate!], %i[git commit!], %i[package build!], %i[assets build!], %i[git tag!]])
      end
    end

    it 'stops before tagging when the assets fail and runs build_assets hooks' do
      allow(assets).to receive(:build!).and_raise('check failed')
      workflow = described_class.new(version: version, changelog: nil, assets: assets)
      workflow.before(:build_assets) { events << :hook }
      workflow.install_tasks
      expect { Rake::Task['release:workflow:preserve'].invoke }.to raise_error('check failed')
      expect(events).to eq([%i[git commit!], %i[package build!], :hook])
    end

    it 'downloads after the release commit and before every build, and makes the package command optional', :aggregate_failures do
      download = instance_double(RubyGemRelease::Downloads)
      allow(download).to receive(:fetch!) { events << %i[download fetch!] }
      allow(assets).to receive(:package_command).and_return(nil)
      workflow = described_class.new(version: version, changelog: nil, assets: assets, download: download)
      workflow.after(:download_files) { events << :hook }
      workflow.install_tasks
      Rake::Task['release:workflow:preserve'].invoke
      expect(events).to eq([%i[git commit!], %i[download fetch!], :hook, %i[package build!], %i[assets build!], %i[git tag!]])
      expect(workflow.download).to be(download)
    end

    it 'wraps download entries and rejects other download values', :aggregate_failures do
      workflow = described_class.new(version: version, changelog: nil, download: [RubyGemRelease::Download::Artifact.new(name: 'gems-*', into: 'pkg/native')])
      expect(workflow.download).to be_a(RubyGemRelease::Downloads)
      expect(workflow.download.entries.map(&:name)).to eq(['gems-*'])
      expect { described_class.new(version: version, changelog: nil, download: 'gems-*') }.to raise_error(ArgumentError, /download must be an array/)
      expect { described_class.new(version: version, changelog: nil, download: []) }.to raise_error(ArgumentError, /nonempty array/)
    end

    it 'rejects other objects and assets without a package command' do
      expect { described_class.new(version: version, changelog: nil, assets: ['dist/*']) }.to raise_error(ArgumentError, /must implement build!/)
      allow(assets).to receive(:package_command).and_return(nil)
      expect { described_class.new(version: version, changelog: nil, assets: assets) }.to raise_error(ArgumentError, /package_command unless download/)
    end
  end

  it 'repeats the bump from the release version without consulting recorded completion' do
    install
    2.times do
      Rake::Task['release:bump'].reenable
      Rake::Task['release:bump'].invoke
    end
    expect(version).to have_received(:increment!).with(from: '2.0.0').twice
    expect(objects.fetch(:git)).to have_received(:commit_next!).twice
  end

  it 'increments the configured next version part from the release version', :aggregate_failures do
    install(next_version: :minor)
    Rake::Task['release:bump'].invoke
    expect(version).to have_received(:increment!).with(from: '2.0.0', part: :minor)
    expect(objects.fetch(:git)).to have_received(:commit_next!).with(having_attributes(next_version: '2.0.1'))
  end

  it 'accepts next version parts as strings' do
    install(next_version: 'major')
    Rake::Task['release:bump'].invoke
    expect(version).to have_received(:increment!).with(from: '2.0.0', part: :major)
  end

  it 'skips the next development version when next_version is nil', :aggregate_failures do
    install(next_version: nil)
    expect { Rake::Task['release:bump'].invoke }.to output("The next development version is disabled.\n").to_stdout
    expect(version).not_to have_received(:increment!)
    expect(objects.fetch(:changelog)).not_to have_received(:next!)
    expect(objects.fetch(:git)).not_to have_received(:commit_next!)
    expect(objects.fetch(:git)).not_to have_received(:push!)
  end

  it 'releases only to GitHub with destinations: [:github]', :aggregate_failures do
    install(destinations: [:github])
    run_callbacks
    expect(objects.fetch(:host)).to have_received(:publish!)
    expect(objects.fetch(:git)).to have_received(:push!).twice
    %i[authenticate! publish! verify_visible!].each { |call| expect(objects.fetch(:publisher)).not_to have_received(call) }
  end

  it 'rejects invalid publish lists', :aggregate_failures do
    [[], [:registry], %i[github host], :github, nil].each do |publish|
      expect { described_class.new(version: version, changelog: nil, destinations: publish) }
        .to raise_error(ArgumentError, 'destinations must be a nonempty list of :github and :rubygems')
    end
  end

  it 'rejects containers without a GitHub Release' do
    assets = instance_double(RubyGemRelease::Assets, build!: nil, artifacts: [], package_command: 'true')
    allow(RubyGemRelease::ContainerPublisher).to receive(:new).and_return(instance_double(RubyGemRelease::ContainerPublisher))

    expect { described_class.new(version: version, changelog: nil, assets: assets, containers: [], destinations: [:rubygems]) }
      .to raise_error(ArgumentError, 'containers require destinations: to include :github.')
  end

  it 'rejects an SBOM without a GitHub Release to attach it to', :aggregate_failures do
    expect { described_class.new(version: version, changelog: nil, sbom: 'sbom.json', destinations: [:rubygems]) }
      .to raise_error(ArgumentError, 'sbom requires destinations: to include :github.')
    expect { described_class.new(version: version, changelog: nil, sbom: 'sbom.json', host: nil) }
      .to raise_error(ArgumentError, 'sbom requires host:, because the SBOM is attached to the hosted release.')
  end

  it 'generates an SBOM for a release of gems, assets, or images, and needs a GitHub Release for it', :aggregate_failures do
    assets = instance_double(RubyGemRelease::Assets, build!: nil, artifacts: [], package_command: 'true')
    allow(RubyGemRelease::ContainerPublisher).to receive(:new).and_return(instance_double(RubyGemRelease::ContainerPublisher))
    [{}, { assets: assets }, { assets: assets, containers: [] }].each do |files|
      expect(described_class.new(version: version, changelog: nil, sbom: { generate: :cyclonedx }, **files).sbom.name).to eq('sbom.cdx.json')
    end
    expect { described_class.new(version: version, changelog: nil, sbom: { generate: :cyclonedx }, destinations: [:rubygems]) }
      .to raise_error(ArgumentError, 'sbom requires destinations: to include :github.')
    expect { described_class.new(version: version, changelog: nil, sbom: { generate: :spdx }) }.to raise_error(ArgumentError, /sbom must be a path,/)
  end

  it 'rejects a GitHub-only release without hosting' do
    expect { described_class.new(version: version, changelog: nil, host: nil, destinations: [:github]) }
      .to raise_error(ArgumentError, 'destinations: [:github] needs a host:, but host: is nil.')
  end

  it 'rejects unknown next version parts at construction', :aggregate_failures do
    [:build, 'disabled', 1, ''].each do |next_version|
      expect { described_class.new(version: version, changelog: nil, next_version: next_version) }
        .to raise_error(ArgumentError, 'next_version must be nil, :major, :minor, or :patch')
    end
  end

  it 'requires custom version objects to accept part: only for non-patch next versions', :aggregate_failures do
    custom = Class.new do
      def read = '1.2.3'
      def set!(value) = value
      def increment!(from:) = from
    end.new
    expect { described_class.new(version: custom, changelog: nil, next_version: :minor) }
      .to raise_error(ArgumentError, "version object's increment! must accept part: to use next_version: :minor")
    expect { described_class.new(version: custom, changelog: nil) }.not_to raise_error
  end

  it 'writes the next minor version through a reference-updating Ruby constant' do
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'version.rb')
      File.write(path, "VERSION = '2.0.0'\n")
      constant = RubyGemRelease::Version::RubyConstant.new(path: path, constant: 'VERSION')
      described_class.new(version: RubyGemRelease::Version::References.new(version: constant, references: {}), changelog: nil, **objects.except(:changelog), next_version: :minor).install_tasks
      Rake::Task['release:bump'].invoke
      expect(File.read(path)).to eq("VERSION = '2.1.0'\n")
    end
  end

  it 'releases a prerelease and prepares the next prerelease, whatever the next version part', :aggregate_failures do
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'version.rb')
      File.write(path, "VERSION = '2.0.0.rc1'\n")
      ENV.update('RELEASE_VERSION' => '2.0.0.rc1', 'GEMSPEC_VERSION' => '2.0.0.rc1')
      constant = RubyGemRelease::Version::RubyConstant.new(path: path, constant: 'VERSION')
      described_class.new(version: constant, changelog: objects.fetch(:changelog), **objects.except(:changelog), next_version: :minor).install_tasks
      run_callbacks
      expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(version: '2.0.0.rc1'), package: objects.fetch(:package))
      expect(objects.fetch(:changelog)).to have_received(:next!).with(have_attributes(version: '2.0.0.rc1', next_version: '2.0.0.rc2'))
      expect(File.read(path)).to eq("VERSION = '2.0.0.rc2'\n")
    end
  end

  it 'rejects an Actions preserve step without a configured workflow' do
    RubyGemRelease::Tasks.install
    expect { Rake::Task['release:workflow:preserve'].invoke }.to raise_error(/must implement preserve!/)
    expect(events).to be_empty
  end

  it 'uses custom validation instead of inferring the release decision' do
    received = nil
    install(validate: lambda { |ctx|
      received = ctx.release
      false
    })
    expect { Rake::Task['release:validate'].invoke }.to raise_error(ArgumentError, /validation failed/)
    expect(received).to have_attributes(version: '1.2.3')
    expect(objects.fetch(:changelog)).not_to have_received(:pending?)
  end

  it 'wires default objects in the existing release order without running during installation', :aggregate_failures do
    install
    expect(events).to be_empty
    run_callbacks
    expect(events).to eq([
                           :read, %i[changelog release!], %i[publisher authenticate!], %i[git commit!], %i[package build!], %i[git tag!],
                           %i[publisher publish!], %i[git push!], %i[host publish!], %i[publisher verify_visible!],
                           :increment, %i[changelog next!], %i[git commit_next!], %i[git push!]
                         ])
  end

  it 'runs configured success and failure callbacks with the appropriate release context', :aggregate_failures do
    received = []
    install = described_class.new(
      version: version,
      changelog: objects.fetch(:changelog),
      success: ->(ctx) { received << [:success, ctx] },
      failure: ->(failure) { received << [:failure, failure] }
    )
    install.install_tasks
    Rake::Task['release:success'].invoke
    Rake::Task['release:failure'].invoke
    expect(received.map(&:first)).to eq(%i[success failure])
    expect(received.first.last).to have_attributes(workflow: install, release: have_attributes(version: '2.0.0', gemspec_version: '1.2.3'))
    expect(received.last.last).to have_attributes(phase: 'unknown', error: nil, context: have_attributes(workflow: install, release: have_attributes(version: '2.0.0', gemspec_version: '1.2.3')))
  end

  it 'makes configured components and the completed next development version available to success' do
    received = nil
    instance = described_class.new(version: version, changelog: objects.fetch(:changelog), success: ->(ctx) { received = ctx })
    instance.install_tasks
    run_callbacks
    Rake::Task['release:success'].invoke
    expect(received.release).to have_attributes(version: '2.0.0', next_version: '2.0.1')
    expect(received.workflow).to equal(instance)
    expect(received.workflow.version).to equal(version)
    expect(received.workflow.git).to equal(objects.fetch(:git))
    expect(received.workflow.publisher).to equal(objects.fetch(:publisher))
  end

  it 'does not record a completed next development iteration when pushing fails' do
    received = nil
    allow(objects.fetch(:git)).to receive(:push!).and_raise('push failed')
    install(failure: ->(failure) { received = failure.context })
    expect { Rake::Task['release:bump'].invoke }.to raise_error('push failed')
    Rake::Task['release:failure'].invoke
    expect(received.release.next_version).to be_nil
  end

  it 'preserves the initial context across version copies', :aggregate_failures do
    received = []
    allow(objects.fetch(:changelog)).to receive(:release!) { |release| received << release }
    allow(objects.fetch(:changelog)).to receive(:next!) { |release| received << release }
    install
    run_callbacks
    expect(received.map { |release| [release.version, release.gemspec_version, release.next_version, release.date] })
      .to eq([['2.0.0', '1.2.3', nil, Date.new(2026, 11, 7)], ['2.0.0', '1.2.3', '2.0.1', Date.new(2026, 11, 7)]])
    expect(received).to all(be_frozen)
    expect(objects.fetch(:git)).to have_received(:commit!).with(an_instance_of(RubyGemRelease::Release))
    expect(objects.fetch(:git)).to have_received(:commit_next!).with(received.last)
    expect(objects.fetch(:host)).to have_received(:publish!).with(an_instance_of(RubyGemRelease::Release), package: objects.fetch(:package))
  end

  it 'sets a selected version before preparing the changelog and preserves the previous version', :aggregate_failures do
    ENV['INPUT_VERSION'] = '3.0.0'
    allow(version).to receive(:set!).with('3.0.0') { events << :set }
    allow(version).to receive(:read).and_return('3.0.0')
    install
    Rake::Task['release:prepare'].invoke
    expect(events).to eq([:set, %i[changelog release!]])
    expect(objects.fetch(:changelog)).to have_received(:release!).with(have_attributes(version: '3.0.0', gemspec_version: '1.2.3'))
  end

  it 'sets a selected version even when changelog updates are disabled', :aggregate_failures do
    ENV['INPUT_VERSION'] = '3.0.0'
    allow(version).to receive(:set!).with('3.0.0')
    described_class.new(version: version, changelog: nil).install_tasks
    Rake::Task['release:prepare'].invoke
    expect(version).to have_received(:set!).with('3.0.0')
    expect(objects.fetch(:changelog)).not_to have_received(:release!)
  end

  it 'passes its execution provider to tasks and uses its selected version during preparation' do
    provider = RubyGemRelease::ExecutionProvider.new(environment: ENV.to_h.merge('INPUT_VERSION' => '3.0.0', 'INPUT_GEMSPEC_PATH' => 'selected.gemspec'))
    allow(version).to receive(:set!).with('3.0.0')
    instance = described_class.new(version: version, changelog: nil, provider: provider)
    instance.install_tasks
    Rake::Task['release:prepare'].invoke
    expect(version).to have_received(:set!).with('3.0.0')
    expect(RubyGemRelease::Package::RubyGem).to have_received(:new).with(gemspec: 'selected.gemspec', directory: nil)
    expect(instance.provider).to equal(provider)
  end

  it 'rejects invalid selected versions before invoking the setter or changelog', :aggregate_failures do
    ENV['INPUT_VERSION'] = '03.0.0'
    allow(version).to receive(:set!)
    install
    expect { Rake::Task['release:prepare'].invoke }.to raise_error(ArgumentError, /invalid version/)
    expect(version).not_to have_received(:set!)
    expect(events).to be_empty
  end

  it 'requires custom version objects to implement read, set!, and increment! at construction' do
    custom = Struct.new(:read, :increment!).new('1.2.3')
    expect { described_class.new(version: custom, changelog: objects.fetch(:changelog)) }.to raise_error(ArgumentError, 'version object must implement set!')
  end

  it 'uses supplied publication objects instead of constructing defaults', :aggregate_failures do
    install(**objects.except(:changelog))
    Rake::Task['release:publish'].invoke
    expect(RubyGemRelease::Package::RubyGem).not_to have_received(:new)
    expect(RubyGemRelease::Publisher::RubyGems).not_to have_received(:new)
    expect(RubyGemRelease::SourceControl::Git).not_to have_received(:new)
    expect(RubyGemRelease::ReleaseHost::GitHub).not_to have_received(:new)
    expect(objects.fetch(:host)).to have_received(:publish!).with(an_instance_of(RubyGemRelease::Release), package: objects.fetch(:package))
  end

  it 'passes the configured package to capture as well as publication' do
    environment = instance_double(RubyGemRelease::Workflow::Environment, capture!: nil)
    allow(RubyGemRelease::Workflow::Environment).to receive(:new).and_return(environment)
    install(**objects.except(:changelog))
    Rake::Task['release:workflow:capture'].invoke
    expect(environment).to have_received(:capture!).with(package: objects.fetch(:package))
    expect(RubyGemRelease::Package::RubyGem).not_to have_received(:new)
  end

  it 'disables hosted releases without skipping package publication', :aggregate_failures do
    install(host: nil)
    Rake::Task['release:publish'].invoke
    expect(events).to eq([%i[publisher authenticate!], %i[git commit!], %i[package build!], %i[git tag!], %i[publisher publish!], %i[git push!],
                          %i[publisher verify_visible!]])
    expect(RubyGemRelease::ReleaseHost::GitHub).not_to have_received(:new)
  end

  it 'disables changelog updates but still increments and commits the next development iteration', :aggregate_failures do
    described_class.new(version: version, changelog: nil).install_tasks
    run_callbacks
    expect(events).to include(:increment, %i[git commit_next!])
    expect(events).not_to include(:read, %i[changelog release!], %i[changelog next!])
  end

  it 'stops publication immediately after a build failure', :aggregate_failures do
    allow(objects.fetch(:package)).to receive(:build!).and_raise('build failed')
    install
    expect { Rake::Task['release:publish'].invoke }.to raise_error('build failed')
    expect(events).to eq([%i[publisher authenticate!], %i[git commit!]])
  end

  it 'fails publication only after the push and hosted release when the registry check fails' do
    allow(objects.fetch(:publisher)).to receive(:verify_visible!).and_raise('Cannot verify RubyGems publication (HTTP 503)')
    install
    expect { Rake::Task['release:publish'].invoke }.to raise_error(/HTTP 503/)
    expect(events.last(3)).to eq([%i[publisher publish!], %i[git push!], %i[host publish!]])
  end

  it 'stops before pushing or creating a hosted release when the registry destination fails' do
    allow(objects.fetch(:publisher)).to receive(:publish!).and_raise('registry unavailable')
    install
    expect { Rake::Task['release:publish'].invoke }.to raise_error('registry unavailable')
    expect(events).to eq([%i[publisher authenticate!], %i[git commit!], %i[package build!], %i[git tag!]])
    expect(objects.fetch(:publisher)).to have_received(:publish!).with(an_instance_of(RubyGemRelease::Release), package: objects.fetch(:package))
  end

  it 'stops before publication operations when destination authentication fails' do
    allow(objects.fetch(:publisher)).to receive(:authenticate!).and_raise('authentication failed')
    install
    expect { Rake::Task['release:publish'].invoke }.to raise_error('authentication failed')
    expect(events).to be_empty
  end

  it 'stops before committing when next development iteration changelog preparation fails', :aggregate_failures do
    allow(objects.fetch(:changelog)).to receive(:next!).and_raise('changelog failed')
    install
    expect { Rake::Task['release:bump'].invoke }.to raise_error('changelog failed')
    expect(events).to eq([:increment])
  end

  it 'runs additive preparation hooks in order inside trusted staging without replacing the changelog' do
    trusted = false
    allow(objects.fetch(:git)).to receive(:stage_changes!) do |&block|
      trusted = true
      block.call
      trusted = false
    end
    workflow = described_class.new(version: version, changelog: objects.fetch(:changelog))
    %i[before after].each do |timing|
      2.times do |index|
        workflow.public_send(timing, :prepare) do |ctx|
          expect(trusted).to be(true)
          expect(ctx).to have_attributes(workflow: workflow, stage: :prepare, hook: timing, hook_index: index + 1)
          events << [timing, index]
        end
      end
    end
    workflow.install_tasks
    Rake::Task['release:prepare'].invoke
    expect(events).to eq([[:before, 0], [:before, 1], :read, %i[changelog release!], [:after, 0], [:after, 1]])
  end

  it 'retains built-in validation and suppresses after hooks when it fails' do
    workflow = described_class.new(version: version, changelog: objects.fetch(:changelog))
    workflow.before(:validate) { events << :before_validate }
    workflow.after(:validate) { events << :after_validate }
    allow(objects.fetch(:changelog)).to receive(:pending?).and_return(false)
    workflow.install_tasks
    expect { Rake::Task['release:validate'].invoke }.to raise_error(ArgumentError, /Nothing to release/)
    expect(events).to eq([:before_validate])
  end

  it 'does not run validation after hooks when a replacement validator returns false' do
    workflow = described_class.new(version: version, changelog: nil, validate: ->(_) { false })
    workflow.after(:validate) { events << :after_validate }
    workflow.install_tasks
    expect { Rake::Task['release:validate'].invoke }.to raise_error(ArgumentError, /callback returned false/)
    expect(events).to be_empty
  end

  it 'supplies the calculated next version before the development commit and distinguishes both pushes' do
    workflow = described_class.new(version: version, changelog: objects.fetch(:changelog))
    %i[next push push_next].each do |stage|
      workflow.after(stage) { |ctx| events << [stage, ctx.release.next_version] }
    end
    workflow.install_tasks
    run_callbacks
    expect(events.last(9)).to eq([
                                   [:push, nil], %i[host publish!], %i[publisher verify_visible!], :increment, %i[changelog next!],
                                   [:next, '2.0.1'], %i[git commit_next!], %i[git push!], [:push_next, '2.0.1']
                                 ])
  end

  it 'preserves result callbacks between ordered hooks and exposes the original failure' do
    workflow = described_class.new(version: version, changelog: nil,
                                   success: ->(_) { events << :success_callback }, failure: ->(_) { events << :failure_callback })
    %i[success failure].each do |stage|
      workflow.before(stage) do |ctx|
        expect(ctx.failure).to be_a(RubyGemRelease::ReleaseFailure) if stage == :failure
        events << :"before_#{stage}"
      end
      workflow.after(stage) { events << :"after_#{stage}" }
    end
    workflow.install_tasks
    Rake::Task['release:success'].invoke
    Rake::Task['release:failure'].invoke
    expect(events).to eq(%i[before_success success_callback after_success before_failure failure_callback after_failure])
  end

  it 'captures the exact failing stage and hook without changing the exception class' do
    Dir.mktmpdir do |directory|
      ENV.update('RELEASE_DATA_DIR' => directory, 'RELEASE_FAILED_STEP_ID' => 'release:prepare')
      received = nil
      workflow = described_class.new(version: version, changelog: nil, failure: ->(failure) { received = failure })
      workflow.before(:prepare) { events << :first }
      workflow.before(:prepare) { raise ArgumentError, 'project notes invalid' }
      workflow.after(:prepare) { events << :after }
      workflow.install_tasks
      expect { Rake::Task['release:prepare'].invoke }.to raise_error(ArgumentError, 'project notes invalid')
      Rake::Task['release:failure'].invoke
      expect(received.error).to have_attributes(original_class: 'ArgumentError', stage: :prepare, hook: :before, hook_index: 2)
      expect(events).to eq([:first])
    end
  end

  it 'reports built-in operation failures with their lifecycle stage' do
    Dir.mktmpdir do |directory|
      ENV.update('RELEASE_DATA_DIR' => directory, 'RELEASE_FAILED_STEP_ID' => 'release:publish')
      received = nil
      allow(objects.fetch(:package)).to receive(:build!).and_raise('build failed')
      install(failure: ->(failure) { received = failure })
      expect { Rake::Task['release:publish'].invoke }.to raise_error('build failed')
      Rake::Task['release:failure'].invoke
      expect(received.error).to have_attributes(stage: :build, hook: nil, hook_index: nil)
    end
  end

  it 'rejects unknown stages and hooks without a block at registration' do
    workflow = described_class.new(version: version, changelog: nil)
    expect { workflow.before(:push_release) { nil } }.to raise_error(ArgumentError, /unknown lifecycle stage/)
    expect { workflow.after(:validate) }.to raise_error(ArgumentError, /requires a block/)
  end

  it 'runs preservation and publication preparation hooks in both tasks' do
    workflow = described_class.new(version: version, changelog: nil, host: nil)
    %i[preserve commit build tag publish host].each do |stage|
      workflow.before(stage) { events << stage }
    end
    workflow.install_tasks
    Rake::Task['release:workflow:preserve'].invoke
    2.times do
      Rake::Task['release:publish'].reenable
      Rake::Task['release:publish'].invoke
    end
    expect(events.count(:preserve)).to eq(1)
    expect(events.count(:build)).to eq(3)
    expect(events.count(:commit)).to eq(3)
    expect(events.count(:tag)).to eq(3)
    expect(events.count(:publish)).to eq(2)
    expect(events).not_to include(:host)
  end

  it 'skips authentication hooks when the destination already verifies the exact publication' do
    allow(objects.fetch(:package)).to receive(:built?).and_return(true)
    allow(objects.fetch(:publisher)).to receive(:published?).and_return(true)
    workflow = described_class.new(version: version, changelog: nil)
    workflow.before(:authenticate) { events << :authenticate_hook }
    workflow.install_tasks
    Rake::Task['release:publish'].invoke
    expect(events).not_to include(:authenticate_hook, %i[publisher authenticate!])
  end

  it 'does not run subsequent hooks after an after hook fails' do
    workflow = described_class.new(version: version, changelog: nil)
    workflow.after(:prepare) { raise 'readme update failed' }
    workflow.after(:prepare) { events << :unreachable }
    workflow.install_tasks
    expect { Rake::Task['release:prepare'].invoke }.to raise_error('readme update failed')
    expect(events).to be_empty
  end

  it 'does not overwrite the original captured error when a failure hook fails' do
    Dir.mktmpdir do |directory|
      ENV.update('RELEASE_DATA_DIR' => directory, 'RELEASE_FAILED_STEP_ID' => 'release:validate')
      workflow = described_class.new(version: version, changelog: nil, validate: ->(_) { raise 'original validation error' })
      workflow.before(:failure) { raise 'notification failed' }
      workflow.after(:failure) { events << :unreachable }
      workflow.install_tasks
      expect { Rake::Task['release:validate'].invoke }.to raise_error('original validation error')
      expect { Rake::Task['release:failure'].invoke }.to raise_error('notification failed')
      original = RubyGemRelease::Workflow::Failure.error_for('release:validate', provider: workflow.provider)
      expect(original).to have_attributes(message: 'original validation error', stage: :validate)
      expect(events).to be_empty
    end
  end

  context 'with release branches' do
    let(:values) { { 'SOURCE_REF' => 'refs/heads/1-2-stable', 'DEFAULT_BRANCH' => 'master', 'INPUT_VERSION' => '' } }
    let(:provider) { RubyGemRelease::ExecutionProvider.new(environment: values) }

    def workflow(**)
      described_class.new(version: version, changelog: nil, provider: provider, branches: %w[master 1-2-stable], **)
    end

    it 'releases from a listed branch with Git on that branch and a hosted release that is not latest', :aggregate_failures do
      expect(workflow.release_branch).to eq('1-2-stable')
      expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(branch: '1-2-stable', directory: nil)
      expect(RubyGemRelease::ReleaseHost::GitHub).to have_received(:new).with(latest: false)
    end

    it 'keeps the default Git and hosting on the default branch and without branches', :aggregate_failures do
      values['SOURCE_REF'] = 'refs/heads/master'
      expect(workflow.release_branch).to be_nil
      expect(described_class.new(version: version, changelog: nil, provider: provider).release_branch).to be_nil
      expect(RubyGemRelease::SourceControl::Git).to have_received(:new).with(branch: nil, directory: nil).twice
      expect(RubyGemRelease::ReleaseHost::GitHub).to have_received(:new).with(no_args).twice
    end

    it 'keeps explicit Git and hosting objects, including no hosting', :aggregate_failures do
      git = instance_double(RubyGemRelease::SourceControl::Git)
      hosting = instance_double(RubyGemRelease::ReleaseHost::GitHub)
      expect(workflow(git: git, host: hosting)).to have_attributes(git: git, host: hosting)
      expect(workflow(host: nil).host).to be_nil
      expect(RubyGemRelease::ReleaseHost::GitHub).not_to have_received(:new)
    end

    it 'loads outside a release, where no ref is known' do
      values.delete('SOURCE_REF')
      expect(workflow.release_branch).to be_nil
    end

    it 'captures only from the listed branches', :aggregate_failures do
      values['SOURCE_REF'] = 'refs/heads/topic'
      expect { workflow.environment.capture! }.to raise_error('Releases must run from an explicitly allowed branch')
      expect { described_class.new(version: version, changelog: nil, provider: provider).environment.capture! }.to raise_error('Releases must run from the default branch')
    end

    it 'checks release prerequisites against the release branch', :aggregate_failures do
      preflight = instance_double(RubyGemRelease::Workflow::Preflight, check!: nil)
      allow(RubyGemRelease::Workflow::Preflight).to receive(:new).and_return(preflight)
      workflow.install_tasks
      Rake::Task['release:workflow:preflight'].invoke
      expect(RubyGemRelease::Workflow::Preflight).to have_received(:new).with(publisher: objects.fetch(:publisher), provider: provider, branch: '1-2-stable', destinations: %i[github rubygems], advise: true)
      expect(preflight).to have_received(:check!)
    end

    it 'rejects invalid branches at construction' do
      expect { described_class.new(version: version, changelog: nil, branches: []) }.to raise_error(ArgumentError, /nonempty array/)
    end
  end

  it 'removes no prereleases on a real release, even with a channel that keeps a few' do
    allow(objects.fetch(:host)).to receive(:prune_prereleases!)
    install(channels: { next: RubyGemRelease::Channel.new(keep: 1) })
    Rake::Task['release:publish'].invoke
    expect(objects.fetch(:host)).not_to have_received(:prune_prereleases!)
  end

  context 'with a prerelease channel' do
    def git(*arguments)
      output, error, status = Open3.capture3('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', *arguments)
      raise error unless status.success?

      output.strip
    end

    def invoke(*phases)
      phases.each do |phase|
        Rake::Task["release:#{phase}"].reenable
        Rake::Task["release:#{phase}"].invoke
      end
    end

    def state
      RubyGemRelease::Workflow::State.new(path: ENV.fetch('RELEASE_STATE_FILE'))
    end

    around do |example|
      Dir.mktmpdir do |directory|
        Dir.chdir(directory) do
          git('init', '--quiet', '-b', 'master')
          git('commit', '--quiet', '--allow-empty', '-m', 'Initial')
          git('tag', 'v1.2.2')
          git('commit', '--quiet', '--allow-empty', '-m', 'Prepare next development iteration, 1.2.3')
          git('commit', '--quiet', '--allow-empty', '-m', 'Add a feature (#7)')
          ENV.update('RELEASE_STATE_FILE' => RubyGemRelease::Workflow::State.create!(directory: directory), 'GEMSPEC_VERSION' => '1.2.3', 'RELEASE_VERSION' => '1.2.3.pre.next.4',
                     'RELEASE_CHANNEL_VERSION' => '1.2.3.pre.next.4', 'INPUT_VERSION' => 'next', 'SOURCE_COMMIT' => git('rev-parse', 'HEAD'))
          example.run
        end
      end
    end

    before { allow(objects.fetch(:git)).to receive_messages(tag_commit: nil, release_notes: nil) }

    let(:notes) { "Changes since v1.2.2:\n\n- Add a feature (#7)\n- Prepare next development iteration, 1.2.3" }

    it 'sets only the version, tags with commit notes, publishes only a GitHub prerelease, and commits nothing back', :aggregate_failures do
      allow(objects.fetch(:changelog)).to receive(:notes)
      install(channels: { next: RubyGemRelease::Channel.new })
      expect { invoke('validate', 'prepare', 'publish', 'bump') }.to output(/The next prerelease commits nothing back, so there is no next development iteration/).to_stdout
      expect(version).to have_received(:set!).with('1.2.3.pre.next.4')
      expect(objects.fetch(:changelog)).not_to have_received(:pending?)
      expect(events).to eq([%i[git commit!], %i[package build!], %i[git tag!], %i[git push!], %i[host publish!]])
      expect(objects.fetch(:git)).to have_received(:tag!).with(have_attributes(version: '1.2.3.pre.next.4'), notes: notes)
      expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(version: '1.2.3.pre.next.4', notes: notes), package: objects.fetch(:package))
      expect(state.snapshot).to eq(next_version: nil, analysis: nil, release_notes: notes)
    end

    it 'publishes the RubyGems prerelease too when the channel lists the destination', :aggregate_failures do
      install(channels: { next: RubyGemRelease::Channel.new(destinations: %i[github rubygems]) })
      invoke('prepare', 'publish')
      expect(events).to eq([%i[publisher authenticate!], %i[git commit!], %i[package build!], %i[git tag!], %i[git push!], %i[publisher publish!],
                            %i[host publish!], %i[publisher verify_visible!]])
    end

    it 'removes old GitHub prereleases of the channel after publishing, keeping the newest', :aggregate_failures do
      allow(objects.fetch(:host)).to receive(:prune_prereleases!) do
        events << %i[host prune_prereleases!]
        %w[v1.2.3-next.1]
      end
      install(channels: { next: RubyGemRelease::Channel.new(keep: 3) })
      invoke('prepare')
      expect { invoke('publish') }.to output("Removed old next prereleases: v1.2.3-next.1.\n").to_stdout
      expect(events.last(2)).to eq([%i[host publish!], %i[host prune_prereleases!]])
      expect(objects.fetch(:host)).to have_received(:prune_prereleases!).with(channel: 'next', keep: 3, current: 'v1.2.3-next.4')
      allow(objects.fetch(:host)).to receive(:prune_prereleases!).and_return([])
      expect { invoke('publish') }.to output("Removed no old next prereleases.\n").to_stdout
      allow(objects.fetch(:host)).to receive(:prune_prereleases!).and_raise(RuntimeError, 'GitHub API request failed (HTTP 422)')
      expect { invoke('publish') }.to raise_error(RuntimeError, 'v1.2.3-next.4 is published, but removing old next prereleases failed; rerun to finish. GitHub API request failed (HTTP 422)')
    end

    it 'keeps every prerelease without keep:' do
      allow(objects.fetch(:host)).to receive(:prune_prereleases!)
      install(channels: { next: RubyGemRelease::Channel.new })
      invoke('prepare', 'publish')
      expect(objects.fetch(:host)).not_to have_received(:prune_prereleases!)
    end

    it 'lists the commits from the first one without a stable tag, up to a limit', :aggregate_failures do
      git('tag', '-d', 'v1.2.2')
      stub_const("#{described_class}::CHANNEL_NOTES_LIMIT", 2)
      install(channels: { next: RubyGemRelease::Channel.new })
      invoke('prepare')
      expect(state.release_notes).to eq("Changes:\n\n- Add a feature (#7)\n- Prepare next development iteration, 1.2.3\n- And earlier commits.")
    end

    it 'uses a changelog that generates notes', :aggregate_failures do
      api = RubyGemRelease::RSpec::ReleaseNotesAPI.new(body: '* Generated', directory: Dir.pwd)
      history = instance_double(RubyGemRelease::Changelog::GitHubReleaseNotes::PreviousRelease, tag: 'v1.2.2')
      described_class.new(version: version, changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new(api: api, history: history), channels: { 'next' => RubyGemRelease::Channel.new }).install_tasks
      invoke('prepare')
      expect(api.requests.first.fetch('parameters')).to include('tag_name' => 'v1.2.3-next.4', 'previous_tag_name' => 'v1.2.2')
      expect(state.release_notes).to eq('* Generated')
    end

    it 'runs a real release without a channel version, and rejects a channel the workflow does not declare', :aggregate_failures do
      ENV.update('INPUT_VERSION' => '', 'RELEASE_CHANNEL_VERSION' => '', 'RELEASE_VERSION' => '1.2.3')
      install(channels: { next: RubyGemRelease::Channel.new })
      invoke('validate', 'prepare', 'publish', 'bump')
      expect(objects.fetch(:changelog)).to have_received(:release!)
      expect(objects.fetch(:git)).to have_received(:commit_next!)
      Rake.application = Rake::Application.new
      ENV['INPUT_VERSION'] = 'beta'
      install(channels: { next: RubyGemRelease::Channel.new })
      expect { invoke('prepare') }.to raise_error(ArgumentError, 'version beta names no declared prerelease channel; declared channels: next')
    end

    it 'skips RubyGems Trusted Publishing in preflight unless the prerelease is published there', :aggregate_failures do
      allow(RubyGemRelease::Workflow::Preflight).to receive(:new).and_return(instance_double(RubyGemRelease::Workflow::Preflight, check!: nil))
      install(channels: { next: RubyGemRelease::Channel.new })
      invoke('workflow:preflight')
      Rake.application = Rake::Application.new
      install(channels: { next: RubyGemRelease::Channel.new(destinations: %i[github rubygems]) })
      invoke('workflow:preflight')
      expect(RubyGemRelease::Workflow::Preflight).to have_received(:new).with(hash_including(destinations: %i[github])).ordered
      expect(RubyGemRelease::Workflow::Preflight).to have_received(:new).with(hash_including(destinations: %i[github rubygems])).ordered
    end

    it 'publishes only to the registry when the channel lists only the destination', :aggregate_failures do
      install(channels: { next: RubyGemRelease::Channel.new(destinations: [:rubygems]) })
      invoke('prepare', 'publish')
      expect(events).to eq([%i[publisher authenticate!], %i[git commit!], %i[package build!], %i[git tag!], %i[git push!], %i[publisher publish!],
                            %i[publisher verify_visible!]])
    end

    it 'publishes nothing when the channel tag check fails before publication' do
      allow(objects.fetch(:git)).to receive(:push!).and_raise(RuntimeError, 'Version 1.2.3 was released meanwhile')
      install(channels: { next: RubyGemRelease::Channel.new(destinations: %i[github rubygems]) })
      invoke('prepare')
      expect { invoke('publish') }.to raise_error(RuntimeError, /released meanwhile/)
      expect(events).not_to include(%i[publisher publish!], %i[host publish!])
    end

    it 'compares the previewed stable version, and writes a single line of notes when the changelog is off', :aggregate_failures do
      described_class.new(version: version, changelog: nil, channels: { next: RubyGemRelease::Channel.new }).install_tasks
      invoke('validate', 'prepare', 'publish')
      expect(objects.fetch(:git)).to have_received(:check_newer_version!).with('1.2.3', build: '1.2.3.pre.next.4').at_least(:once)
      expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(notes: 'Release 1.2.3.pre.next.4.'), package: objects.fetch(:package))
    end

    it 'refuses to prepare a channel run without the channel version from capture' do
      ENV['RELEASE_CHANNEL_VERSION'] = ''
      install(channels: { next: RubyGemRelease::Channel.new })
      expect { invoke('prepare') }.to raise_error(ArgumentError, 'version next names a prerelease channel, but capture computed no RELEASE_CHANNEL_VERSION')
    end

    it 'rejects invalid channels at construction', :aggregate_failures do
      expect { described_class.new(version: version, changelog: nil, host: nil, channels: { next: RubyGemRelease::Channel.new }) }
        .to raise_error(ArgumentError, 'channels next publish to :github, but host: is nil; use destinations: [:rubygems]')
      expect(described_class.new(version: version, changelog: nil, host: nil, channels: { next: RubyGemRelease::Channel.new(destinations: [:rubygems]) })).to be_a(described_class)
      expect { described_class.new(version: version, changelog: nil, channels: { Next: RubyGemRelease::Channel.new }) }.to raise_error(ArgumentError, /invalid prerelease channel "Next"/)
      expect { described_class.new(version: version, changelog: nil, channels: { minor: RubyGemRelease::Channel.new }) }.to raise_error(ArgumentError, /reserved version words/)
      expect { described_class.new(version: version, changelog: nil, channels: { :next => RubyGemRelease::Channel.new, 'next' => RubyGemRelease::Channel.new }) }
        .to raise_error(ArgumentError, 'channels must have unique names: next')
      [{ next: nil }, { next: {} }, ['next']].each do |channels|
        expect { described_class.new(version: version, changelog: nil, channels: channels) }
          .to raise_error(ArgumentError, 'channels must map channel names to RubyGemRelease::Channel objects')
      end
      [0, -1, 1.5, '3'].each do |keep|
        expect { RubyGemRelease::Channel.new(keep: keep) }.to raise_error(ArgumentError, 'channel keep must be a positive Integer or nil')
      end
      expect { RubyGemRelease::Channel.new(destinations: [:rubygems], keep: 3) }.to raise_error(ArgumentError, 'channel keep removes GitHub Releases, so destinations must include :github')
      expect(RubyGemRelease::Channel.new(keep: 3)).to have_attributes(keep: 3, destinations: [:github])
      expect { described_class.new(version: version, changelog: nil, host: Object.new, channels: { next: RubyGemRelease::Channel.new(keep: 3) }) }
        .to raise_error(ArgumentError, 'channels next use keep:, but host does not implement prune_prereleases!')
      [[], [:registry], %i[github host], 'github'].each do |destinations|
        expect { RubyGemRelease::Channel.new(destinations: destinations) }.to raise_error(ArgumentError, 'channel destinations must be a nonempty list of :github and :rubygems')
      end
      expect { RubyGemRelease::Workflow::SemanticRubyGem.new(version: version, channels: { next: RubyGemRelease::Channel.new }) }
        .to raise_error(ArgumentError, 'semantic releases do not support prerelease channels; use Workflow::RubyGem')
    end

    it 'rejects a channel in the semantic and reviewed workflows at capture', :aggregate_failures do
      [RubyGemRelease::Workflow::SemanticRubyGem.new(version: version, host: nil),
       RubyGemRelease::Workflow::ReviewedRubyGem.new(package: objects.fetch(:package), branches: ['master'], provider: RubyGemRelease::ExecutionProvider.new(environment: ENV.to_h.merge('SOURCE_REF' => 'refs/heads/master')))].each do |workflow|
        expect { workflow.environment.capture! }.to raise_error(ArgumentError, /Workflow::(Semantic|Reviewed)RubyGem does not support prerelease channels, such as version next/)
      end
    end
  end

  context 'with generated release notes' do
    let(:notes) { "## What's Changed\n\n* Add a feature by @dev in https://github.com/owner/example/pull/7\n" }
    let(:history) { instance_double(RubyGemRelease::Changelog::GitHubReleaseNotes::PreviousRelease, tag: nil) }

    before do
      @directory = Dir.mktmpdir
      @api = RubyGemRelease::RSpec::ReleaseNotesAPI.new(body: notes, directory: directory)
      ENV.update('RELEASE_STATE_FILE' => RubyGemRelease::Workflow::State.create!(directory: directory), 'GEMSPEC_VERSION' => '2.0.0', 'SOURCE_COMMIT' => 'b' * 40)
      allow(objects.fetch(:git)).to receive(:stage_changes!) do |&block|
        events << %i[git stage_changes!]
        block.call
      end
      allow(objects.fetch(:git)).to receive_messages(tag_commit: nil, release_notes: nil)
    end

    attr_reader :directory, :api

    def generator
      RubyGemRelease::Changelog::GitHubReleaseNotes.new(api: api, history: history)
    end

    def state
      RubyGemRelease::Workflow::State.new(path: ENV.fetch('RELEASE_STATE_FILE'))
    end

    after { FileUtils.remove_entry(directory) }

    def invoke(*phases)
      phases.each do |phase|
        Rake::Task["release:#{phase}"].reenable
        Rake::Task["release:#{phase}"].invoke
      end
    end

    it 'generates notes once before edits and publishes the recorded text on every retry', :aggregate_failures do
      described_class.new(version: version, changelog: generator).install_tasks
      invoke('validate', 'prepare')
      expect(api.requests).to eq([{ 'path' => 'releases/generate-notes', 'parameters' => { 'tag_name' => 'v2.0.0', 'target_commitish' => 'b' * 40 } }])
      expect(history).to have_received(:tag).with(head: 'b' * 40, below: '2.0.0').once
      expect(events.first).to eq(%i[git stage_changes!])
      expect(state.release_notes).to eq(notes.strip)
      invoke('prepare', 'publish', 'publish', 'bump')
      expect(api.requests.size).to eq(1)
      expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(version: '2.0.0', notes: notes.strip), package: objects.fetch(:package)).twice
      expect(state.snapshot).to eq(next_version: '2.0.1', analysis: nil, release_notes: notes.strip)
      expect(objects.fetch(:git)).to have_received(:tag!).with(have_attributes(version: '2.0.0'), notes: notes.strip).twice
    end

    it 'reads the notes from the pushed release tag on a rerun instead of generating them', :aggregate_failures do
      allow(objects.fetch(:git)).to receive_messages(tag_commit: 'a' * 40, release_notes: 'Notes from the tag.')
      described_class.new(version: version, changelog: generator).install_tasks
      invoke('prepare', 'publish')
      expect(api.requests).to be_empty
      expect(state.release_notes).to eq('Notes from the tag.')
      expect(objects.fetch(:git)).to have_received(:release_notes).with('2.0.0')
      expect(objects.fetch(:host)).to have_received(:publish!).with(have_attributes(notes: 'Notes from the tag.'), package: objects.fetch(:package))
    end

    it 'records generated notes as the tag keeps them, so every run publishes the same text', :aggregate_failures do
      api = RubyGemRelease::RSpec::ReleaseNotesAPI.new(body: "\r\n* Change\r\n\r\n", directory: directory)
      described_class.new(version: version, changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new(api: api, history: history)).install_tasks
      invoke('prepare', 'publish')
      expect(state.release_notes).to eq('* Change')
      expect(objects.fetch(:git)).to have_received(:tag!).with(anything, notes: '* Change')
    end

    it 'rejects a pushed release tag without notes instead of generating different ones', :aggregate_failures do
      allow(objects.fetch(:git)).to receive(:tag_commit).and_return('a' * 40)
      described_class.new(version: version, changelog: generator).install_tasks
      expect { invoke('prepare') }.to raise_error(ArgumentError, 'Release tag v2.0.0 has no generated release notes in its message')
      expect(api.requests).to be_empty
      expect(events).to be_empty
    end

    it 'stops preparation without edits or recorded notes when generation fails' do
      failing = RubyGemRelease::RSpec::ReleaseNotesAPI.new(body: notes, directory: directory, failure: 'GitHub API request failed (HTTP 403): Forbidden')
      described_class.new(version: version, changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new(api: failing, history: history)).install_tasks
      expect { invoke('prepare') }.to raise_error(RuntimeError, /HTTP 403/)
      expect(events).to be_empty
      expect(state.release_notes).to be_nil
    end

    it 'rejects publication from a state without generated notes instead of generating them', :aggregate_failures do
      described_class.new(version: version, changelog: generator).install_tasks
      expect { invoke('publish') }.to raise_error(ArgumentError, 'release state has no generated release notes; rerun preparation')
      expect(api.requests).to be_empty
      expect(events).to eq([%i[publisher authenticate!]])
    end

    it 'rejects recorded notes without a changelog that generates them', :aggregate_failures do
      state.record_release_notes!(notes)
      install
      %w[prepare publish].each do |phase|
        expect { invoke(phase) }.to raise_error(ArgumentError, 'recorded release notes require a changelog that generates them')
      end
      expect(events).to eq([%i[publisher authenticate!]])
    end
  end

  it 'retains concurrency checks before registry publication' do
    allow(objects.fetch(:git)).to receive(:tag!).and_raise('Default branch advanced; start a new release')
    install
    expect { Rake::Task['release:publish'].invoke }.to raise_error(/Default branch advanced/)
    expect(objects.fetch(:publisher)).not_to have_received(:publish!)
    expect(objects.fetch(:package)).to have_received(:build!)
  end

  it 'runs result hooks without requiring replacement result callbacks' do
    workflow = described_class.new(version: version, changelog: nil)
    workflow.after(:success) { events << :success_hook }
    workflow.after(:failure) { events << :failure_hook }
    workflow.install_tasks
    Rake::Task['release:success'].invoke
    Rake::Task['release:failure'].invoke
    expect(events).to eq(%i[success_hook failure_hook])
  end
end
