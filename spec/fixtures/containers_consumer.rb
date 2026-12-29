# frozen_string_literal: true

require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/assets'
require 'ruby-gem-release/container_target'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/rspec'

# Points the client at the spec's loopback registry instead of https://ghcr.io.
class LoopbackContainer < RubyGemRelease::ContainerTarget
  private

  def origin
    ENV.fetch('CONSUMER_REGISTRY')
  end
end

assets = RubyGemRelease::Assets.new(
  files: ['dist/*'],
  package_command: [Gem.ruby, 'tasks/package.rb'],
  artifact_check_command: [Gem.ruby, '-e', '']
)

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: (RubyGemRelease::Changelog::KeepAChangelog.new if File.file?('CHANGELOG.md')),
  channels: { next: RubyGemRelease::Channel.new(destinations: ENV.fetch('CONSUMER_PUBLISH', 'github').split.map(&:to_sym)) },
  assets: (assets unless ENV['CONSUMER_WITHOUT_ASSETS']),
  containers: [LoopbackContainer.new(registry: 'ghcr.io', repository: 'acme/widget', images: [ENV.fetch('CONSUMER_IMAGES', 'example-*.tar')])],
  sbom: ENV['CONSUMER_SBOM'] == 'generate' ? { generate: :cyclonedx } : ENV.fetch('CONSUMER_SBOM', nil),
  destinations: ENV.fetch('CONSUMER_DESTINATIONS', 'github rubygems').split.map(&:to_sym),
  provider: RubyGemRelease::RSpec::Provider.new,
  publisher: RubyGemRelease::RSpec::SimulatedRegistry.new,
  host: RubyGemRelease::RSpec::SimulatedReleaseHost.new
).install_tasks
