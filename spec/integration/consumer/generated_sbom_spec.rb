# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'

RSpec.describe 'Generated SBOM integration' do
  include RubyGemRelease::RSpec

  # As `bundle install` writes it before the release, with the gem at its development version.
  let(:lockfile) do
    <<~LOCK
      PATH
        remote: .
        specs:
          example (0.2.0)
            leaf (~> 1)

      GEM
        remote: https://rubygems.org/
        specs:
          checker (3.0.0)
          leaf (1.4.0)
            twig
          twig (2.0.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        checker
        example!
    LOCK
  end
  let(:document) { 'sbom.cdx.json' }

  def write_project(project, ignored: '')
    { 'Rakefile' => File.read('spec/fixtures/sbom_consumer.rb'), '.gitignore' => ignored,
      'rgr.json' => JSON.generate('sbom' => { 'generate' => 'cyclonedx' }, 'changelog-format' => 'disabled', 'channels' => { 'next' => {} }),
      'lib/example/version.rb' => "module Example\n  VERSION = '0.2.0'\nend\n",
      'example.gemspec' => "require_relative 'lib/example/version'\nGem::Specification.new do |spec|\n  spec.name = 'example'\n  " \
                           "spec.version = Example::VERSION\n  spec.authors = ['Fixture']\n  spec.summary = 'SBOM fixture'\n  spec.files = ['lib/example/version.rb']\n  " \
                           "spec.add_dependency 'leaf', '~> 1'\n  spec.add_development_dependency 'checker'\nend\n" }.each { |path, content| project.write(path, content) }
    project.write('Gemfile.lock', lockfile)
    project.commit!('Initial release')
    project.environment['CONSUMER_WITHOUT_BUILD'] = 'true'
  end

  def data(project, *path)
    File.join(project.environment.fetch('RELEASE_DATA_DIR'), *path)
  end

  def preserve(project, version: '0.3.0')
    project.environment['INPUT_VERSION'] = version
    %w[release:workflow:capture release:prepare release:validate release:workflow:resolve release:workflow:preserve].each { |name| project.run_task(name) }
  end

  def hosted(project)
    File.read(data(project, 'hosting', 'assets', document))
  end

  it 'signs and attaches the SBOM of the release version, and changes nothing in the checkout', :aggregate_failures do
    with_release_project do |project|
      write_project(project, ignored: "/Gemfile.lock\n")
      project.environment.update('INPUT_ATTESTATIONS' => 'sbom', 'RELEASE_ATTESTATIONS' => ' sbom')
      preserve(project)
      project.run_task('release:workflow:attestation_subjects')
      project.run_task('release:publish')
      expect(Dir.children(data(project, 'hosting', 'assets'))).to eq([document])
      expect(hosted(project)).to eq(File.read(data(project, 'release-attestation-sbom.json')))
      sbom = JSON.parse(hosted(project))
      expect(sbom['metadata']['component']).to include('name' => 'example', 'version' => '0.3.0', 'purl' => 'pkg:gem/example@0.3.0')
      expect(Time.iso8601(sbom['metadata']['timestamp']).to_i).to eq(project.environment.fetch('SOURCE_DATE_EPOCH').to_i)
      expect(sbom['components'].map { |component| component['purl'] }).to eq(%w[pkg:gem/leaf@1.4.0 pkg:gem/twig@2.0.0])
      expect(hosted(project)).not_to include(project.directory)
      expect(project.git('status', '--porcelain')).to eq('')
      expect(File.read(File.join(project.checkout, 'Gemfile.lock'))).to eq(lockfile)
    end
  end

  # A new runner has none of the retained files, and checks out the source commit of the run.
  def new_runner(project, source)
    %w[release-assets release-sbom.json release.gem release.json release.bundle].each { |name| FileUtils.rm_rf(data(project, name)) }
    project.git('switch', '--quiet', 'master')
    project.git('reset', '--quiet', '--hard', source)
  end

  it 'generates the same bytes in a rerun, and never replaces the hosted SBOM when a dependency changed', :aggregate_failures do
    with_release_project do |project|
      write_project(project, ignored: "/Gemfile.lock\n")
      source = project.git('rev-parse', 'HEAD')
      preserve(project)
      project.run_task('release:publish')
      first = hosted(project)

      new_runner(project, source)
      preserve(project)
      expect(File.read(data(project, 'release-assets', document))).to eq(first)
      project.run_task('release:publish')

      new_runner(project, source)
      project.write('Gemfile.lock', lockfile.gsub('1.4.0', '1.5.0'))
      preserve(project)
      expect { project.run_task('release:publish') }.to raise_error(/Hosted asset differs: sbom.cdx.json/)
      expect(hosted(project)).to eq(first)
    end
  end

  it 'generates the SBOM in a dry run, and stops one without a lockfile before the tag', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment['INPUT_DRY_RUN'] = 'true'
      preserve(project)
      expect(JSON.parse(File.read(data(project, 'release-assets', document)))).to include('bomFormat' => 'CycloneDX')
    end
    with_release_project do |project|
      write_project(project)
      project.git('rm', '--quiet', 'Gemfile.lock')
      project.commit!('Remove the lockfile')
      project.environment['INPUT_DRY_RUN'] = 'true'
      expect { preserve(project) }.to raise_error(/takes its versions from Gemfile.lock, which is missing\. Run bundle install,/)
      expect(project.git('tag')).to eq('')
    end
  end

  it 'lists the generated SBOM with the assets, and never replaces an asset with its name', :aggregate_failures do
    with_release_project do |project|
      write_project(project, ignored: "/dist/\n")
      FileUtils.mkdir_p(File.join(project.checkout, 'dist'))
      project.environment['CONSUMER_ASSETS'] = 'dist/*'
      project.write("dist/#{document}", '{}')
      source = project.git('rev-parse', 'HEAD')
      expect { preserve(project) }.to raise_error(/A release asset has the name of the generated SBOM: sbom\.cdx\.json\./)
      expect([project.git('tag'), Dir.exist?(data(project, 'release-assets'))]).to eq(['', false])

      new_runner(project, source)
      FileUtils.rm(File.join(project.checkout, 'dist', document))
      preserve(project)
      expect(JSON.parse(File.read(data(project, 'release-assets', 'example-0.3.0.assets.json')))['assets'].map { |asset| asset['name'] }).to eq(['tool.txt', document])
      project.run_task('release:publish')
      expect(JSON.parse(hosted(project))['metadata']['component']).to include('name' => 'example', 'version' => '0.3.0')
    end
  end

  it 'describes a channel build at its own version' do
    with_release_project do |project|
      write_project(project)
      project.git('tag', 'v0.1.0')
      project.git('push', '--quiet', 'origin', 'v0.1.0')
      project.release!(version: 'next')
      expect(JSON.parse(hosted(project))['metadata']['component']).to include('version' => '0.2.0.pre.next.1')
    end
  end

  # A hook writes the file, as `npm sbom` or another tool of the project does.
  def include_file(project, content)
    project.write('rgr.json', JSON.generate('sbom' => { 'generate' => 'cyclonedx', 'include' => ['build/*.cdx.json'] }, 'changelog-format' => 'disabled'))
    project.write('tasks/sbom.rb', "require 'fileutils'\nFileUtils.mkdir_p('build')\nFile.write('build/portal.cdx.json', #{JSON.generate(content).dump})\n")
    project.commit!('Include a file')
    project.environment.delete('CONSUMER_WITHOUT_BUILD')
  end

  it 'includes a CycloneDX file that a hook writes', :aggregate_failures do
    with_release_project do |project|
      write_project(project, ignored: "/build/\n/Gemfile.lock\n")
      include_file(project, bomFormat: 'CycloneDX', specVersion: '1.6', components: [{ type: 'library', name: 'left', version: '1.0.0', purl: 'pkg:npm/left@1.0.0?vcs_url=https%3A%2F%2Fuser%3Ase%252Fcret%40host%2Fleft' }])
      project.release!(version: '0.3.0')
      included = JSON.parse(hosted(project))['components'].last
      expect(included).to eq('bom-ref' => 'portal.cdx.json#/components/0', 'type' => 'library', 'name' => 'left', 'version' => '1.0.0', 'purl' => 'pkg:npm/left@1.0.0?vcs_url=https://host/left')
      expect(project.git('status', '--porcelain')).to eq('')
    end
  end

  it 'stops before the tag when an included file cannot be included or is missing', :aggregate_failures do
    [[{ bomFormat: 'SPDX' }, %r{Cannot include build/portal\.cdx\.json in the generated SBOM}], [nil, %r{sbom includes "build/\*\.cdx\.json", which matches no file\.}]].each do |content, message|
      with_release_project do |project|
        write_project(project, ignored: "/build/\n")
        include_file(project, content)
        project.environment['CONSUMER_WITHOUT_BUILD'] = 'true' unless content
        expect { project.release!(version: '0.3.0') }.to raise_error(message)
        expect([project.git('tag'), project.git('ls-remote', '--tags', 'origin')]).to eq(['', ''])
      end
    end
  end
end
