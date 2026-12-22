# frozen_string_literal: true

require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/rspec'

loaded = $LOADED_FEATURES.find { |path| path.end_with?('/ruby-gem-release/changelog/github_release_notes.rb') }
expected = File.join(ENV.fetch('RELEASE_TEST_LIB'), 'ruby-gem-release/changelog/github_release_notes.rb')
raise 'Consumer loaded the wrong release library' unless loaded && File.realpath(loaded) == File.realpath(expected)

module NoGitHub
  def capture3(*command)
    raise 'Unexpected GitHub request' if command.first == 'gh'

    super
  end
end
Open3.singleton_class.prepend(NoGitHub)

class RecordingHosting < RubyGemRelease::RSpec::SimulatedReleaseHost
  def publish!(release, package:)
    super
    File.open(File.join(ENV.fetch('RELEASE_DATA_DIR'), 'hosted-notes.jsonl'), 'a') { |file| file.puts JSON.generate(release.notes) }
  end
end

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new(api: RubyGemRelease::RSpec::ReleaseNotesAPI.new(body: ENV.fetch('CONSUMER_NOTES'))),
  provider: RubyGemRelease::RSpec::Provider.new,
  publisher: RubyGemRelease::RSpec::SimulatedRegistry.new,
  host: RecordingHosting.new
).install_tasks
