# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'
require_relative '../../fixtures/tag_only_project'

RSpec.describe 'Hook commit integration' do
  include RubyGemRelease::RSpec

  include_context 'with a tag-only project'

  def with_project(version: '0.0.0', **settings)
    with_release_project do |project|
      source = write_project(project, changelog: "# Changelog\n\n## [Unreleased]\n\n### Added\n\n- A feature.\n\n#{section('0.2.0', 'A feature.')}", version: version)
      project.environment.update(settings.transform_keys { |name| "CONSUMER_#{name}" })
      yield project, source
    end
  end

  def expect_nothing_pushed(project, source)
    expect(remote(project, 'for-each-ref', '--format=%(objectname) %(refname)')).to eq("#{source} refs/heads/master")
  end

  def registry(project)
    Dir.glob('registry/*.gem', base: project.environment.fetch('RELEASE_DATA_DIR'))
  end

  # The registry gets a stable gem before the push, so only a commit made right before the push comes after it.
  [
    ['push', '0.3.0', ['after prepare', 'after commit', 'before tag', 'after tag', 'after preserve', 'before push']],
    ['push', 'next', ['before tag', 'before push']],
    ['none', '0.2.0', ['before validate', 'before commit', 'after commit', 'before publish']],
    ['pull_request', '0.3.0', ['before tag', 'after preserve']]
  ].each do |updates, version, places|
    places.each do |place|
      it "refuses a commit made #{place} for #{version} with #{updates}", :aggregate_failures do
        with_project('BRANCH_UPDATES' => updates, 'COMMIT' => place) do |project, source|
          expect { release(project, version: version) }.to raise_error(/A command or a hook moved HEAD from \h{7}, which is the (?:last|source) commit of this release/)
          expect_nothing_pushed(project, source)
          expect(registry(project).size).to eq(place == 'before push' && version != 'next' ? 1 : 0)
        end
      end
    end
  end

  # The gem and the tag are public by now, so the error only keeps the commit off the branches.
  %w[push pull_request].each do |updates|
    ['after host', 'before next', 'after next', 'after commit_next'].each do |place|
      it "keeps a commit made #{place} out of the branches with #{updates}", :aggregate_failures do
        with_project('BRANCH_UPDATES' => updates, 'COMMIT' => place) do |project, _source|
          expect { release(project, version: '0.3.0') }.to raise_error(/A command or a hook moved HEAD from \h{7}, which is the last commit of this release/)
          expect(remote(project, 'log', '--all', '--format=%s')).not_to include('More')
          expect(remote(project, 'log', '-1', '--format=%s', 'v0.3.0')).to eq('Prepare release 0.3.0')
        end
      end
    end
  end

  it 'keeps an amended next development commit out of the branch' do
    with_project('BRANCH_UPDATES' => 'push', 'AMEND' => 'after commit_next') do |project, _source|
      expect { release(project, version: '0.3.0') }.to raise_error(/A command or a hook moved HEAD from \h{7}, which is the last commit of this release/)
      expect(remote(project, 'log', '-1', '--format=%s', 'master')).to eq('Prepare release 0.3.0')
    end
  end

  it 'refuses a reset to an older commit' do
    with_project('BRANCH_UPDATES' => 'none', 'RESET' => 'before commit') do |project, source|
      project.git('commit', '--quiet', '--allow-empty', '--message', 'Second')
      project.git('push', '--quiet', 'origin', 'HEAD:master')
      expect { release(project, version: '0.2.0') }.to raise_error(/moved HEAD from \h{7}, which is the source commit of this release, to #{source[0, 7]}/)
      expect(remote(project, 'tag')).to eq('')
    end
  end

  it 'refuses a commit of the package command' do
    command = 'mkdir -p dist && echo x > dist/a.txt && git commit --quiet --allow-empty --message More'
    with_project('BRANCH_UPDATES' => 'push', 'PACKAGE_COMMAND' => command) do |project, source|
      project.git('config', 'core.excludesFile', File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'ignored').tap { |path| File.write(path, "dist/\n") })
      expect { release(project, version: '0.3.0') }.to raise_error(/A command or a hook moved HEAD/)
      expect_nothing_pushed(project, source)
    end
  end

  ['before commit', 'before tag'].each do |place|
    it "refuses a commit made #{place} when the release tags the source commit" do
      with_project('TAG_UPDATES' => 'none', 'COMMIT' => place, 'CHANGELOG' => 'none', version: '0.3.0') do |project, source|
        expect { release(project, version: '0.3.0') }.to raise_error(/moved HEAD from #{source[0, 7]}/)
        expect_nothing_pushed(project, source)
      end
    end
  end

  it 'refuses a commit before the build, and builds nothing' do
    with_project('BRANCH_UPDATES' => 'push', 'COMMIT' => 'after commit', 'FAILURE' => 'after build') do |project, _source|
      expect { release(project, version: '0.3.0') }.to raise_error(/A command or a hook moved HEAD/)
    end
  end

  def run_steps(project, names)
    names.each { |name| project.run_task(name) }
  end

  # Runs a release whose step fails at a stage, and then that step again in the same checkout.
  def repeat_step(project, step, failure, version)
    steps = %w[release:workflow:capture release:prepare release:validate release:workflow:resolve release:workflow:preserve release:publish release:bump release:success]
    new_run(project)
    project.environment['INPUT_VERSION'] = version
    run_steps(project, steps.take(steps.index(step)))
    fail_at(project, failure) { expect { project.run_task(step) }.to raise_error(/The service is unavailable/) }
    project.environment.delete('RELEASE_TEST_FAILURES')
    run_steps(project, steps.drop(steps.index(step)))
  end

  [['push', '0.3.0'], ['pull_request', '0.3.0'], ['none', '0.2.0'], ['push', 'next']].each do |updates, version|
    ['before build', 'before tag'].each do |failure|
      it "runs a step that failed #{failure} again for #{version} with #{updates}" do
        with_project('BRANCH_UPDATES' => updates) do |project, source|
          repeat_step(project, 'release:workflow:preserve', failure, version)
          expect(remote(project, 'log', '-1', '--format=%P', remote(project, 'tag'))).to eq(source)
        end
      end
    end
  end

  { 'push' => 'master', 'pull_request' => 'release/v0.3.0' }.each do |updates, branch|
    ['after commit_next', 'after push_next'].each do |failure|
      next if updates == 'pull_request' && failure == 'after push_next'

      it "runs a step that failed #{failure} again with #{updates}" do
        with_project('BRANCH_UPDATES' => updates) do |project, _source|
          repeat_step(project, 'release:bump', failure, '0.3.0')
          expect(remote(project, 'log', '--format=%s', branch)).to eq("Prepare next development iteration, 0.3.1\nPrepare release 0.3.0\nInitial commit")
          next if updates == 'push'

          pull_requests = JSON.parse(File.read(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'hosting/pull_requests.json')))
          expect(pull_requests.map { |item| item.fetch('body') }).to contain_exactly(match(/- \h{40} is the release commit.*\n- \h{40} prepares 0\.3\.1 development/))
        end
      end
    end
  end
end
