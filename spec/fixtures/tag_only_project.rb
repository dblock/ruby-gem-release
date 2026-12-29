# frozen_string_literal: true

# A project that releases without changing its branch, and a new runner for each release.
RSpec.shared_context 'with a tag-only project' do
  let(:gemspec) do
    <<~RUBY
      require_relative 'lib/example/version'
      Gem::Specification.new do |spec|
        spec.name = 'example'
        spec.version = Example::VERSION
        spec.authors = ['Fixture']
        spec.summary = 'Tag-only release fixture'
        spec.files = ['lib/example/version.rb']
      end
    RUBY
  end

  def section(version, note)
    "## [#{version}] - 2026-01-0#{version[2]}\n\n### Added\n\n- #{note}\n"
  end

  def write_project(project, version: '0.0.0', changelog: "# Changelog\n\n#{section('0.2.0', 'A feature.')}\n#{section('0.1.0', 'First release.')}")
    project.environment.update('RELEASE_TEST_LIB' => ENV.fetch('RELEASE_CONSUMER_LIB', File.expand_path('lib')))
    project.write('Rakefile', File.read('spec/fixtures/tag_only_consumer.rb'))
    project.write('CHANGELOG.md', changelog)
    project.write('lib/example/version.rb', "module Example\n  VERSION = '#{version}'\nend\n")
    project.write('example.gemspec', gemspec)
    project.commit!('Initial commit')
    project.git('rev-parse', 'HEAD')
  end

  # A new run starts from a commit of the branch, as on a new runner, with only the tags of the remote.
  def new_run(project, commit = 'origin/master')
    project.git('switch', '--quiet', 'master')
    project.git('reset', '--quiet', '--hard', commit)
    tags = project.git('tag').split("\n")
    project.git('tag', '--delete', *tags) unless tags.empty?
    project.git('fetch', '--quiet', '--tags', 'origin')
  end

  def release(project, version: '', from: 'origin/master')
    new_run(project, from)
    project.release!(version: version)
  end

  def remote(project, *arguments)
    project.git('--git-dir', project.remote, *arguments)
  end

  def commit(project, message, path = 'lib/example.rb')
    project.git('switch', '--quiet', 'master')
    project.git('reset', '--quiet', '--hard', 'origin/master')
    project.write(path, "# #{message}\n")
    project.commit!(message)
    project.git('rev-parse', 'HEAD')
  end

  def fail_at(project, stage)
    project.environment['CONSUMER_FAILURE'] = stage
    yield
  ensure
    project.environment.delete('CONSUMER_FAILURE')
  end

  def published(project)
    Dir.children(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'registry')).grep(/\.gem\z/).sort
  end

  # A change that a side branch started before a release, and that a merge brings to the branch after it.
  def merge_side_branch(project, from:, version: nil)
    project.git('switch', '--quiet', '--force-create', 'side', from)
    project.write('lib/side.rb', "# Side\n")
    project.write('lib/example/version.rb', "module Example\n  VERSION = '#{version}'\nend\n") if version
    project.commit!('Change it on the side')
    side = project.git('rev-parse', 'HEAD')
    project.git('switch', '--quiet', 'master')
    project.git('merge', '--quiet', '--no-ff', '--message', 'Merge the side branch', 'side')
    project.git('push', '--quiet', 'origin', 'master')
    side
  end
end
