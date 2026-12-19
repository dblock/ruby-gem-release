# frozen_string_literal: true

require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/rspec'

loaded = $LOADED_FEATURES.find { |path| path.end_with?('/ruby-gem-release/version/channel.rb') }
expected = File.join(ENV.fetch('RELEASE_TEST_LIB'), 'ruby-gem-release/version/channel.rb')
raise 'Consumer loaded the wrong release library' unless loaded && File.realpath(loaded) == File.realpath(expected)

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  channels: { next: RubyGemRelease::Channel.new(publish: ENV.fetch('CONSUMER_PUBLISH', 'hosting').split.map(&:to_sym)) },
  provider: RubyGemRelease::RSpec::Provider.new,
  destination: RubyGemRelease::RSpec::Destination.new,
  hosting: RubyGemRelease::RSpec::Hosting.new
).install_tasks
