# frozen_string_literal: true

require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/assets'
require 'ruby-gem-release/rspec'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: nil,
  assets: RubyGemRelease::Assets.new(
    files: ['dist/*'],
    package_command: [Gem.ruby, 'tasks/package.rb'],
    artifact_check_command: [Gem.ruby, 'tasks/check.rb', '{artifact-directory}', '{release-version}']
  ),
  provider: RubyGemRelease::RSpec::Provider.new,
  publisher: RubyGemRelease::RSpec::SimulatedRegistry.new,
  host: RubyGemRelease::RSpec::SimulatedReleaseHost.new
).install_tasks
