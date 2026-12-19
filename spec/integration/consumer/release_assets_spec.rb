# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'

RSpec.describe 'Release assets integration' do
  include RubyGemRelease::RSpec

  def write_project(project)
    project.write('Rakefile', File.read('spec/fixtures/release_assets_consumer.rb'))
    project.write('.gitignore', "/dist/\n")
    project.write('lib/example/version.rb', "module Example\n  VERSION = '0.2.0'\nend\n")
    project.write('example.gemspec', "require_relative 'lib/example/version'\nGem::Specification.new do |spec|\n  spec.name = 'example'\n  " \
                                     "spec.version = Example::VERSION\n  spec.authors = ['Fixture']\n  spec.summary = 'Release assets fixture'\n  " \
                                     "spec.files = ['lib/example/version.rb']\nend\n")
    %w[package check].each { |name| project.write("tasks/#{name}.rb", File.read("spec/fixtures/release_assets/#{name}.rb")) }
  end

  it 'packages once on the release commit, checks retained copies, and attaches them with an inventory on retries', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.commit!('Initial release')
      artifacts = project.environment.fetch('RELEASE_DATA_DIR')

      project.environment['INPUT_VERSION'] = ''
      %w[release:workflow:capture release:validate release:prepare release:workflow:resolve release:workflow:checkpoint release:publish release:publish release:bump].each do |name|
        project.run_task(name)
      end

      release_commit = project.git('--git-dir', project.remote, 'rev-parse', 'v0.2.0^{commit}')
      inventory = JSON.parse(File.read(File.join(artifacts, 'hosting', 'assets', 'example-0.2.0.assets.json')))
      expect(inventory.slice('name', 'version', 'commit')).to eq('name' => 'example', 'version' => '0.2.0', 'commit' => release_commit)
      expect(inventory.fetch('assets').map { |asset| asset.fetch('name') }).to eq(%w[count example-installer.sh])
      expect(File.read(File.join(artifacts, 'hosting', 'assets', 'example-installer.sh'))).to eq("echo 0.2.0\n")
      expect(File.read(File.join(artifacts, 'release-assets', 'count'))).to eq('1')
      expect(File.readlines(File.join(artifacts, 'checks.log'), chomp: true)).to eq(%w[0.2.0 0.2.0 0.2.0])
      expect(File).to exist(File.join(artifacts, 'hosting', '0.2.0.gem'))
      expect(project.git('status', '--porcelain')).to eq('')
    end
  end
end
