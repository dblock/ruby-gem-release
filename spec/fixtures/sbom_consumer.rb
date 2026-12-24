# frozen_string_literal: true

require 'ruby-gem-release/configuration'
require 'ruby-gem-release/assets'
require 'ruby-gem-release/rspec'

# The setting is in the configuration file, and a hook writes the file on the release commit.
options = {
  provider: RubyGemRelease::RSpec::Provider.new,
  publisher: RubyGemRelease::RSpec::SimulatedRegistry.new,
  host: RubyGemRelease::RSpec::SimulatedReleaseHost.new
}
if ENV['CONSUMER_ASSETS']
  options[:assets] = RubyGemRelease::Assets.new(
    files: [ENV.fetch('CONSUMER_ASSETS')], package_command: [Gem.ruby, '-e', 'File.write("dist/tool.txt", "tool")'], artifact_check_command: [Gem.ruby, '-e', '']
  )
end

workflow = RubyGemRelease::Configuration.new.workflow(**options)
workflow.before(:build_assets) { system(Gem.ruby, 'tasks/sbom.rb', exception: true) } unless ENV['CONSUMER_WITHOUT_BUILD']
workflow.install_tasks
