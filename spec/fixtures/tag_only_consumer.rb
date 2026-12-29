# frozen_string_literal: true

require 'ruby-gem-release/workflow/semantic_ruby_gem'

if (now = ENV.fetch('CONSUMER_NOW', nil))
  Time.define_singleton_method(:now) { at(Integer(now)) }
end
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/rspec'

loaded = $LOADED_FEATURES.find { |path| path.end_with?('/ruby-gem-release/source_control/release_history.rb') }
expected = File.join(ENV.fetch('RELEASE_TEST_LIB'), 'ruby-gem-release/source_control/release_history.rb')
raise 'Consumer loaded the wrong release library' unless loaded && File.realpath(loaded) == File.realpath(expected)

options = {
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  branch_updates: ENV.fetch('CONSUMER_BRANCH_UPDATES', 'none').to_sym,
  provider: RubyGemRelease::RSpec::Provider.new,
  publisher: RubyGemRelease::RSpec::SimulatedRegistry.new,
  host: RubyGemRelease::RSpec::SimulatedReleaseHost.new
}
options[:tag_updates] = ENV['CONSUMER_TAG_UPDATES'].to_sym if ENV['CONSUMER_TAG_UPDATES']
options[:release_references] = { 'README.md' => [/version (?<version>[\d.]+)/] } if ENV['CONSUMER_REFERENCES']
options[:branches] = ENV['CONSUMER_BRANCHES'].split if ENV['CONSUMER_BRANCHES']
options[:changelog] = nil if ENV['CONSUMER_CHANGELOG'] == 'none'
options[:assets] = RubyGemRelease::Assets.new(files: ['dist/*.txt'], package_command: ['sh', '-c', ENV.fetch('CONSUMER_PACKAGE_COMMAND')], artifact_check_command: ['true']) if ENV['CONSUMER_PACKAGE_COMMAND']
options[:destinations] = [:github] if ENV['CONSUMER_GITHUB_ONLY']
options = { changelog: RubyGemRelease::Changelog::KeepAChangelog.new, channels: { next: RubyGemRelease::Channel.new } }.merge(options) unless ENV['CONSUMER_SEMANTIC']
workflow = if ENV['CONSUMER_SEMANTIC']
             RubyGemRelease::Workflow::SemanticRubyGem.new(**options)
           else
             RubyGemRelease::Workflow::RubyGem.new(**options)
           end
if ENV['CONSUMER_FAILURE']
  stage, timing = ENV.fetch('CONSUMER_FAILURE').split.reverse
  workflow.public_send(timing || :before, stage.to_sym) { raise 'The service is unavailable.' }
end
workflow.after(:prepare) { File.write('generated.txt', 'Generated.') } if ENV['CONSUMER_HOOK']
# A commit that the hook makes only once, as one with content would be.
if ENV['CONSUMER_COMMIT']
  timing, stage = ENV.fetch('CONSUMER_COMMIT').split
  workflow.public_send(timing, stage.to_sym) do
    system('git', 'commit', '--quiet', '--allow-empty', '--message', 'More', exception: true) unless `git log -1 --format=%s`.chomp == 'More'
  end
end
if ENV['CONSUMER_RESET']
  timing, stage = ENV.fetch('CONSUMER_RESET').split
  workflow.public_send(timing, stage.to_sym) { system('git', 'reset', '--quiet', '--soft', 'HEAD~1', exception: true) }
end
if ENV['CONSUMER_AMEND']
  timing, stage = ENV.fetch('CONSUMER_AMEND').split
  workflow.public_send(timing, stage.to_sym) do
    File.write('amended.txt', 'Amended.')
    system('git add amended.txt && git commit --quiet --amend --no-edit', exception: true)
  end
end
workflow.install_tasks
