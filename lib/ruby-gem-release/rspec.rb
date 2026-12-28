# frozen_string_literal: true

require 'tmpdir'
require_relative 'rspec/download_source'
require_relative 'rspec/release_test_project'
require_relative 'rspec/provider'
require_relative 'rspec/publication'
require_relative 'rspec/release_notes_api'

module RubyGemRelease
  module RSpec
    def with_release_project
      Dir.mktmpdir('ruby-gem-release-') do |directory|
        project = ReleaseTestProject.new(directory: directory)
        yield project
      ensure
        project&.close
      end
    end
  end
end
