# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'

RSpec.describe 'GitHub release notes integration' do
  include RubyGemRelease::RSpec

  let(:notes) { "## What's Changed\n\n* Add a feature by @dev in https://github.com/owner/example/pull/7\n" }

  def write_project(project)
    project.environment['RELEASE_TEST_LIB'] = ENV.fetch('RELEASE_CONSUMER_LIB', File.expand_path('lib'))
    project.write('Rakefile', File.read('spec/fixtures/github_release_notes_consumer.rb'))
    project.write('lib/example/version.rb', "module Example\n  VERSION = '0.2.0'\nend\n")
    project.write('example.gemspec', "require_relative 'lib/example/version'\nGem::Specification.new do |spec|\n  spec.name = 'example'\n  " \
                                     "spec.version = Example::VERSION\n  spec.authors = ['Fixture']\n  spec.summary = 'GitHub release notes fixture'\n  " \
                                     "spec.files = ['lib/example/version.rb']\nend\n")
  end

  it 'generates notes once during preparation, keeps them in the tag, and publishes the recorded text on retries without a changelog file', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.commit!('Initial release')
      project.git('tag', 'v0.1.0')
      project.write('lib/example.rb', "module Example; end\n")
      project.commit!('Add a feature (#7)')
      project.git('push', '--quiet', 'origin', 'v0.1.0')
      source = project.git('rev-parse', 'HEAD')
      artifacts = project.environment.fetch('RELEASE_DATA_DIR')
      requests = -> { RubyGemRelease::RSpec::ReleaseNotesAPI.new(body: '', directory: artifacts).requests }

      project.environment.update('INPUT_VERSION' => '', 'CONSUMER_NOTES' => notes)
      %w[release:workflow:capture release:validate release:prepare release:workflow:resolve release:workflow:checkpoint].each { |name| project.run_task(name) }
      expect(requests.call).to eq([{ 'path' => 'releases/generate-notes',
                                     'parameters' => { 'tag_name' => 'v0.2.0', 'target_commitish' => source, 'previous_tag_name' => 'v0.1.0' } }])

      project.environment['CONSUMER_NOTES'] = 'Different notes after preparation.'
      %w[release:prepare release:publish release:publish release:bump release:success].each { |name| project.run_task(name) }
      expect(requests.call.size).to eq(1)
      expect(File.readlines(File.join(artifacts, 'hosted-notes.jsonl')).map { |line| JSON.parse(line) }).to eq([notes.strip, notes.strip])
      expect(project.git('--git-dir', project.remote, 'tag')).to eq("v0.1.0\nv0.2.0")
      expect(project.git('--git-dir', project.remote, 'tag', '-l', '--format=%(contents:subject)%0a%(contents:body)', 'v0.2.0')).to eq("Release 0.2.0.\n#{notes.strip}")
      expect(project.remote_file('master', 'lib/example/version.rb')).to include("VERSION = '0.2.1'")
      expect(project.git('--git-dir', project.remote, 'ls-tree', '-r', '--name-only', 'master')).not_to include('CHANGELOG')
      expect(project.git('status', '--porcelain')).to eq('')
    end
  end
end
