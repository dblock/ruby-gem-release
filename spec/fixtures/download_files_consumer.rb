# frozen_string_literal: true

require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/assets'
require 'ruby-gem-release/downloads'
require 'ruby-gem-release/rspec'

source = RubyGemRelease::RSpec::DownloadSource.new(
  artifacts: {
    'binary-linux' => { 'example-linux' => "linux\n" },
    'binary-macos' => { 'example-macos' => "macos\n" },
    'release-gem-0.2.0-1-1' => { 'release.gem' => 'recovery' }
  },
  urls: { 'https://example.com/data/table.txt' => "table\n" }
)

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: nil,
  download: RubyGemRelease::Downloads.new(
    [
      RubyGemRelease::Download::Artifact.new(name: '*', into: 'pkg/binaries'),
      RubyGemRelease::Download::Url.new(url: 'https://example.com/data/table.txt', sha256: Digest::SHA256.hexdigest("table\n"), into: 'pkg/data')
    ],
    fetcher: source
  ),
  assets: RubyGemRelease::Assets.new(files: ['pkg/binaries/*'], artifact_check_command: [Gem.ruby, '-e', 'abort unless Dir.children(ARGV[0]).size == 3', '{artifact-directory}']),
  provider: RubyGemRelease::RSpec::Provider.new,
  publisher: RubyGemRelease::RSpec::SimulatedRegistry.new,
  host: RubyGemRelease::RSpec::SimulatedReleaseHost.new
).install_tasks
