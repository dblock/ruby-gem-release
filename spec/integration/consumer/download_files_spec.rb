# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'
require 'rubygems/package'

RSpec.describe 'Download files integration' do
  include RubyGemRelease::RSpec

  def write_project(project)
    project.write('Rakefile', File.read('spec/fixtures/download_files_consumer.rb'))
    project.write('.gitignore', "/pkg/\n")
    project.write('lib/example/version.rb', "module Example\n  VERSION = '0.2.0'\nend\n")
    project.write('example.gemspec', "require_relative 'lib/example/version'\nGem::Specification.new do |spec|\n  spec.name = 'example'\n  " \
                                     "spec.version = Example::VERSION\n  spec.authors = ['Fixture']\n  spec.summary = 'Download files fixture'\n  " \
                                     "spec.files = ['lib/example/version.rb'] + Dir['pkg/data/*']\nend\n")
  end

  it 'downloads once after the release commit, packs files into the gem, and attaches downloaded assets', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.commit!('Initial release')
      artifacts = project.environment.fetch('RELEASE_DATA_DIR')

      project.environment['INPUT_VERSION'] = ''
      %w[release:workflow:capture release:validate release:prepare release:workflow:resolve release:workflow:checkpoint release:publish release:publish release:bump].each do |name|
        project.run_task(name)
      end

      requests = RubyGemRelease::RSpec::DownloadSource.new(directory: artifacts).requests
      expect(requests).to eq([['artifacts'], ['url', 'https://example.com/data/table.txt']])
      hosted = Dir.children(File.join(artifacts, 'hosting', 'assets'))
      expect(hosted).to contain_exactly('example-linux', 'example-macos', 'example-0.2.0.assets.json')
      gem = Gem::Package.new(File.join(artifacts, 'hosting', '0.2.0.gem'))
      expect(gem.contents).to contain_exactly('lib/example/version.rb', 'pkg/data/table.txt')
      expect(File).not_to exist(File.join(project.checkout, 'pkg/binaries/release.gem'))
      expect(project.git('status', '--porcelain')).to eq('')
    end
  end
end
