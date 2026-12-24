# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'

RSpec.describe 'SBOM integration' do
  include RubyGemRelease::RSpec

  let(:build) do
    <<~RUBY
      require 'json'
      require_relative '../lib/example/version'
      Dir.mkdir('dist') unless Dir.exist?('dist')
      File.write('dist/example.spdx.json', JSON.generate('spdxVersion' => 'SPDX-2.3', 'SPDXID' => 'SPDXRef-DOCUMENT', 'name' => Example::VERSION, 'comment' => File.read('NOTES')))
    RUBY
  end
  let(:settings) { { 'sbom' => 'dist/example.spdx.json', 'changelog-format' => 'disabled', 'channels' => { 'next' => {} } } }

  def write_project(project, sbom: build)
    { 'Rakefile' => File.read('spec/fixtures/sbom_consumer.rb'), 'rgr.json' => JSON.generate(settings), '.gitignore' => "/dist/\n", 'NOTES' => "First.\n", 'tasks/sbom.rb' => sbom,
      'lib/example/version.rb' => "module Example\n  VERSION = '0.2.0'\nend\n",
      'example.gemspec' => "require_relative 'lib/example/version'\nGem::Specification.new do |spec|\n  spec.name = 'example'\n  " \
                           "spec.version = Example::VERSION\n  spec.authors = ['Fixture']\n  spec.summary = 'SBOM fixture'\n  " \
                           "spec.files = ['lib/example/version.rb']\nend\n" }.each { |path, content| project.write(path, content) }
    project.commit!('Initial release')
  end

  def data(project, *path)
    File.join(project.environment.fetch('RELEASE_DATA_DIR'), *path)
  end

  def preserve(project, version: '')
    project.environment['INPUT_VERSION'] = version
    %w[release:workflow:capture release:prepare release:validate release:workflow:resolve release:workflow:preserve].each { |name| project.run_task(name) }
  end

  # The tag on the remote, the published gem, the hosted gem, and the hosted assets.
  def published(project)
    [project.git('--git-dir', project.remote, 'tag'), *%w[registry hosting].map { |name| Dir.glob("#{name}/*.gem", base: data(project)) },
     Dir.glob('*', base: data(project, 'hosting', 'assets')).sort]
  end

  def subjects(project)
    File.readlines(data(project, 'release-attestation-subjects.txt'), chomp: true).map { |line| line.split('  ').last }
  end

  it 'attaches the SBOM without assets and without any attestation' do
    with_release_project do |project|
      write_project(project)
      preserve(project)
      project.run_task('release:publish')
      expect(published(project)).to eq(['v0.2.0', ['registry/0.2.0.gem'], ['hosting/0.2.0.gem'], ['example.spdx.json']])
    end
  end

  it 'publishes nothing until every requested kind was made', :aggregate_failures do
    { 'sbom' => ['', 'build-provenance'], 'build-provenance sbom' => [' sbom', 'build-provenance '] }.each do |requested, incomplete|
      with_release_project do |project|
        write_project(project)
        project.environment.update('INPUT_ATTESTATIONS' => requested, 'CONSUMER_ASSETS' => 'dist/*')
        preserve(project)
        project.run_task('release:workflow:attestation_subjects')
        expect(subjects(project)).to eq(%w[example-0.2.0.gem example.spdx.json tool.txt example-0.2.0.assets.json])
        incomplete.each do |made|
          project.environment['RELEASE_ATTESTATIONS'] = made
          expect { project.run_task('release:publish') }.to raise_error(/but the attestation step produced no such attestation\. Nothing was published\./)
          expect(published(project)).to eq(['', [], [], []])
        end
        project.environment['RELEASE_ATTESTATIONS'] = requested
        expect(project.run_task('release:publish')).to match(/Publishing 4 files with .*SBOM attestation\./)
        expect(published(project).last).to eq(%w[example-0.2.0.assets.json example.spdx.json tool.txt])
      end
    end
  end

  [nil, 'dist/*.txt'].each do |assets|
    it "signs and publishes the retained bytes, not a later build, #{assets ? 'with' : 'without'} assets", :aggregate_failures do
      with_release_project do |project|
        write_project(project, sbom: "#{build}File.write('dist/example.spdx.json', File.read('dist/example.spdx.json').sub('First', Time.now.to_f.to_s))\n")
        project.environment.update('INPUT_ATTESTATIONS' => 'sbom', 'RELEASE_ATTESTATIONS' => ' sbom')
        project.environment['CONSUMER_ASSETS'] = assets if assets
        preserve(project)
        retained = File.read(data(project, 'release-assets', 'example.spdx.json'))
        project.write('dist/example.spdx.json', 'a later build')
        project.run_task('release:workflow:attestation_subjects')
        expect(File.read(data(project, 'release-attestation-sbom.json'))).to eq(retained)
        project.run_task('release:publish')
        expect(File.read(data(project, 'hosting', 'assets', 'example.spdx.json'))).to eq(retained)
        expect(File.read(File.join(project.checkout, 'dist', 'example.spdx.json'))).not_to eq(retained)
      end
    end
  end

  it 'publishes nothing when the retained SBOM changed after it was signed', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment.update('INPUT_ATTESTATIONS' => 'sbom', 'RELEASE_ATTESTATIONS' => ' sbom')
      preserve(project)
      project.run_task('release:workflow:attestation_subjects')
      File.write(data(project, 'release-assets', 'example.spdx.json'), '{"spdxVersion":"SPDX-2.3","SPDXID":"other"}')
      expect { project.run_task('release:publish') }.to raise_error(/The retained SBOM changed: example.spdx.json\./)
      expect(published(project)).to eq(['', [], [], []])
    end
  end

  it 'stops at capture when sbom is asked for without the setting', :aggregate_failures do
    settings.delete('sbom')
    with_release_project do |project|
      write_project(project)
      project.environment['INPUT_ATTESTATIONS'] = 'sbom'
      expect { project.run_task('release:workflow:capture') }.to raise_error(/no sbom setting names the file/)
      expect(project.git('status', '--porcelain')).to eq('')
    end
  end

  { 'missing' => ['', /is missing\./], 'invalid' => ["Dir.mkdir('dist'); File.write('dist/example.spdx.json', '{}')", /must be SPDX 2 JSON/] }.each do |problem, (script, message)|
    it "stops before the tag, also in a dry run, when the SBOM is #{problem}", :aggregate_failures do
      with_release_project do |project|
        write_project(project, sbom: script)
        project.environment['INPUT_DRY_RUN'] = 'true'
        expect { preserve(project) }.to raise_error(message)
        expect(project.git('tag')).to eq('')
        expect(published(project)).to eq(['', [], [], []])
      end
    end
  end

  # A new runner has none of the retained files, and checks out the source commit of the run.
  def new_runner(project, source)
    %w[release-assets release-sbom.json release.gem release.json release.bundle].each { |name| FileUtils.rm_rf(data(project, name)) }
    FileUtils.rm_rf(File.join(project.checkout, 'dist'))
    project.git('switch', '--quiet', 'master')
    project.git('reset', '--quiet', '--hard', source)
  end

  it 'builds the SBOM of the release commit in a rerun after the branch advanced, and never replaces the hosted one', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      source = project.git('rev-parse', 'HEAD')
      preserve(project, version: '0.3.0')
      project.run_task('release:publish')
      hosted = File.read(data(project, 'hosting', 'assets', 'example.spdx.json'))
      expect(JSON.parse(hosted)).to include('name' => '0.3.0')
      project.write('NOTES', "Second.\n")
      project.commit!('Advance')
      project.git('push', '--quiet', 'origin', 'HEAD:master')

      new_runner(project, source)
      preserve(project, version: '0.3.0')
      project.run_task('release:publish')
      expect(File.read(data(project, 'release-assets', 'example.spdx.json'))).to eq(hosted)

      new_runner(project, source)
      project.environment['CONSUMER_WITHOUT_BUILD'] = 'true'
      project.write('dist/example.spdx.json', hosted.sub('First', 'Second'))
      preserve(project, version: '0.3.0')
      expect { project.run_task('release:publish') }.to raise_error(/Hosted asset differs: example.spdx.json/)
      expect(File.read(data(project, 'hosting', 'assets', 'example.spdx.json'))).to eq(hosted)
    end
  end

  it 'attests and attaches the SBOM of a channel build', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.git('tag', 'v0.1.0')
      project.git('push', '--quiet', 'origin', 'v0.1.0')
      project.environment.update('INPUT_ATTESTATIONS' => 'sbom', 'RELEASE_ATTESTATIONS' => ' sbom')
      allow(project).to receive(:run_task).and_wrap_original do |original, name, **options|
        original.call('release:workflow:attestation_subjects') if name == 'release:publish'
        original.call(name, **options)
      end
      project.release!(version: 'next')
      expect(subjects(project)).to eq(%w[example-0.2.0.pre.next.1.gem example.spdx.json])
      expect(published(project).last).to eq(['example.spdx.json'])
    end
  end
end
