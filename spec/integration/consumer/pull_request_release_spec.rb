# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/rspec'

RSpec.describe 'Pull request release integration' do
  include RubyGemRelease::RSpec

  let(:gemspec) do
    <<~RUBY
      require_relative 'lib/example/version'
      Gem::Specification.new do |spec|
        spec.name = 'example'
        spec.version = Example::VERSION
        spec.authors = ['Fixture']
        spec.summary = 'Pull request release fixture'
        spec.files = ['lib/example/version.rb']
      end
    RUBY
  end

  def write_project(project, version: '0.1.0')
    project.environment.update('RELEASE_TEST_LIB' => ENV.fetch('RELEASE_CONSUMER_LIB', File.expand_path('lib')), 'CONSUMER_BRANCH_UPDATES' => 'pull_request')
    project.write('Rakefile', File.read('spec/fixtures/tag_only_consumer.rb'))
    project.write('CHANGELOG.md', "# Changelog\n\n## [Unreleased]\n\n### Added\n\n- First release.\n")
    project.write('lib/example/version.rb', "module Example\n  VERSION = '#{version}'\nend\n")
    project.write('example.gemspec', gemspec)
    project.commit!('Initial commit')
    project.git('rev-parse', 'HEAD')
  end

  def checkout(project, commit = 'origin/master')
    project.git('fetch', '--quiet', 'origin')
    project.git('checkout', '--quiet', '--force', '-B', 'master', commit)
    FileUtils.rm_f(File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'prepared-tree'))
  end

  # A new run starts from a commit of the branch, as on a new runner, with only the tags of the remote.
  def release(project, version: '', from: 'origin/master')
    checkout(project, from)
    tags = project.git('tag').split("\n")
    project.git('tag', '--delete', *tags) unless tags.empty?
    project.git('fetch', '--quiet', '--tags', 'origin')
    project.release!(version: version)
  end

  def remote(project, *arguments)
    project.git('--git-dir', project.remote, *arguments)
  end

  def commit(project, message, path = 'lib/example.rb', content = "# #{message}\n")
    checkout(project)
    project.write(path, content)
    project.commit!(message)
    project.git('rev-parse', 'HEAD')
  end

  def add_note(project, note)
    commit(project, note, 'CHANGELOG.md', with_note(remote(project, 'show', 'master:CHANGELOG.md'), note))
  end

  def with_note(changelog, note)
    "#{changelog.sub(/^## \[Unreleased\]\n*/, '').sub("# Changelog\n\n", "# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n- #{note}\n\n").strip}\n"
  end

  def pull_requests_path(project)
    File.join(project.environment.fetch('RELEASE_DATA_DIR'), 'hosting/pull_requests.json')
  end

  def pull_requests(project)
    File.file?(pull_requests_path(project)) ? JSON.parse(File.read(pull_requests_path(project))) : []
  end

  def change_pull_request(project, **changes)
    items = pull_requests(project)
    items.last.merge!(changes.transform_keys(&:to_s))
    File.write(pull_requests_path(project), JSON.generate(items))
  end

  def merge(project, method, branch = 'release/v0.1.0')
    checkout(project)
    case method
    when :merge then project.git('merge', '--quiet', '--no-ff', '-m', "Merge pull request #1 from owner/#{branch}", "origin/#{branch}")
    when :rebase then project.git('cherry-pick', '--allow-empty', "origin/master..origin/#{branch}")
    when :squash
      project.git('merge', '--quiet', '--squash', "origin/#{branch}")
      project.git('commit', '--quiet', '-m', "Release #{branch.delete_prefix('release/v')} (#1)")
    end
    project.git('push', '--quiet', 'origin', 'master')
    change_pull_request(project, state: 'merged', merge_commit: project.git('rev-parse', 'HEAD'))
  end

  # Brings the maintenance release 0.1.1 to its branch, and then that branch to master, whose changelog wins.
  def merge_maintenance(project, method)
    project.git('switch', '--quiet', '--detach', 'origin/0-1-stable')
    project.git('fetch', '--quiet', 'origin')
    project.git('merge', '--quiet', *(method == :squash ? %w[--squash] : %w[--no-ff --no-edit]), 'origin/release/v0.1.1')
    project.git('commit', '--quiet', '--message', 'Release 0.1.1 (#2)') if method == :squash
    project.git('push', '--quiet', 'origin', 'HEAD:0-1-stable')
    change_pull_request(project, state: 'merged', merge_commit: project.git('rev-parse', 'HEAD'))
    merged = project.git('rev-parse', 'HEAD')
    checkout(project)
    project.git('merge', '--quiet', '--no-ff', '--no-edit', '--strategy', 'ours', merged)
    project.git('push', '--quiet', 'origin', 'master')
  end

  # Pushes a commit with a changelog entry to a new branch, and runs the next release from that branch.
  def add_note_on(project, branch, from)
    checkout(project, from)
    changelog = File.join(project.checkout, 'CHANGELOG.md')
    File.write(changelog, with_note(File.read(changelog), 'A repair'))
    project.git('commit', '--quiet', '--all', '--message', 'A repair')
    project.git('push', '--quiet', 'origin', "HEAD:refs/heads/#{branch}")
    project.environment['SOURCE_REF'] = "refs/heads/#{branch}"
  end

  def block_pull_requests(project)
    FileUtils.mkdir_p(pull_requests_path(project))
    yield
  ensure
    FileUtils.rmdir(pull_requests_path(project))
  end

  def failing(project, stage)
    project.environment['CONSUMER_FAILURE'] = stage
    yield
  ensure
    project.environment.delete('CONSUMER_FAILURE')
  end

  it 'pushes only the tag, and opens a pull request with the release and next version commits', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      release(project)

      expect(remote(project, 'rev-parse', 'master')).to eq(source)
      expect(remote(project, 'log', '-1', '--format=%B', 'v0.1.0')).to eq("Prepare release 0.1.0\n\nBranch-Updates: pull-request")
      expect(remote(project, 'rev-parse', 'v0.1.0^', 'release/v0.1.0^')).to eq("#{source}\n#{remote(project, 'rev-parse', 'v0.1.0')}")
      expect(project.remote_file('release/v0.1.0', 'lib/example/version.rb')).to include("VERSION = '0.1.1'")
      expect(pull_requests(project)).to contain_exactly(include('branch' => 'release/v0.1.0', 'base' => 'master', 'title' => 'Release 0.1.0', 'state' => 'open'))
      expect(pull_requests(project).first.fetch('body')).to eq(<<~MARKDOWN)
        This pull request brings release 0.1.0 to `master`. The release is already published.

        - #{remote(project, 'rev-parse', 'v0.1.0')} is the release commit, tagged `v0.1.0`.
        - #{remote(project, 'rev-parse', 'release/v0.1.0')} prepares 0.1.1 development.

        Merge it before the next release. Any merge method works.
      MARKDOWN
    end
  end

  %i[merge rebase squash].each do |method|
    it "releases again after the pull request is merged with #{method}", :aggregate_failures do
      with_release_project do |project|
        write_project(project)
        release(project)
        merge(project, method)
        add_note(project, 'A repair.')
        release(project)

        expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.1")
        changelog = project.remote_file('v0.1.1', 'CHANGELOG.md')
        expect(changelog).to match(/\[0\.1\.1\].*A repair\..*\[0\.1\.0\].*First release\./m)
        expect(pull_requests(project).map { |item| item.fetch('title') }).to eq(['Release 0.1.0', 'Release 0.1.1'])
      end
    end
  end

  it 'refuses a new release until the pull request is merged into the branch, and says what to do', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      release(project)
      commit(project, 'A later change')
      expect { release(project, version: '0.2.0') }.to raise_error(%r{last release 0\.1\.0 is still open: https://example\.com/pull/1; merge it before the next release})
      expect(project.git('status', '--porcelain', '--', 'lib', 'CHANGELOG.md')).to eq('')
      change_pull_request(project, state: 'closed')
      expect { release(project, version: '0.2.0') }.to raise_error(/was closed without merging.*reopen and merge it, or merge the tag v0\.1\.0 into master, before the next release/)
      change_pull_request(project, state: 'open', base: 'other')
      expect { release(project, version: '0.2.0') }.to raise_error(/does not go to master.*change its base to master and merge it, or merge the tag v0\.1\.0 into master/)
      File.write(pull_requests_path(project), '[]')
      expect { release(project, version: '0.2.0') }.to raise_error(%r{has no pull request from release/v0\.1\.0 into master; run the release of 0\.1\.0 again from commit #{source}})
      expect(remote(project, 'tag')).to eq('v0.1.0')
    end
  end

  %i[rebase squash].each do |method|
    it "releases after the default branch is renamed, when the pull request was merged with #{method}", :aggregate_failures do
      with_release_project do |project|
        write_project(project)
        release(project)
        merge(project, method)
        add_note_on(project, 'main', 'origin/master')
        remote(project, 'symbolic-ref', 'HEAD', 'refs/heads/main')
        project.git('push', '--quiet', 'origin', '--delete', 'master')
        project.environment['DEFAULT_BRANCH'] = 'main'
        release(project, version: '0.2.0', from: 'origin/main')
        expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0")
        expect(pull_requests(project).map { |item| item.fetch('base') }).to eq(%w[master main])
      end
    end

    it "releases from a branch cut after the pull request was merged with #{method}, but not from one cut before", :aggregate_failures do
      with_release_project do |project|
        source = write_project(project)
        project.environment['CONSUMER_BRANCHES'] = 'master 0-1-stable old-stable'
        release(project)
        merge(project, method)
        add_note_on(project, 'old-stable', source)
        expect { release(project, version: '0.1.1', from: 'origin/old-stable') }.to raise_error(/does not go to old-stable.*merge the tag v0\.1\.0 into old-stable, before the next release/)
        add_note_on(project, '0-1-stable', 'origin/master')
        release(project, version: '0.1.1', from: 'origin/0-1-stable')
        expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.1")
        expect(pull_requests(project).last.fetch('base')).to eq('0-1-stable')
      end
    end
  end

  %i[rebase squash merge].each do |method|
    it "refuses a new release from a commit before a merge with #{method}", :aggregate_failures do
      with_release_project do |project|
        source = write_project(project)
        release(project)
        merge(project, method)
        expect { release(project, version: '0.2.0', from: source) }.to raise_error(/commit #{source} does not include the merge of the last release 0\.1\.0 into master; run the release from a newer commit of master/)
        expect(remote(project, 'tag')).to eq('v0.1.0')
      end
    end

    it "runs a release again from its own commit after a merge with #{method}", :aggregate_failures do
      with_release_project do |project|
        source = write_project(project)
        release(project)
        merge(project, method)
        release(project, version: '0.1.0', from: source)
        expect(remote(project, 'tag')).to eq('v0.1.0')
        expect(pull_requests(project).size).to eq(1)
      end
    end
  end

  %i[squash merge].each do |method|
    it "finishes a release after a maintenance release reached the branch with #{method}", :aggregate_failures do
      with_release_project do |project|
        write_project(project)
        project.environment['CONSUMER_BRANCHES'] = 'master 0-1-stable'
        release(project)
        merge(project, method)
        add_note_on(project, '0-1-stable', 'v0.1.0')
        project.environment['SOURCE_REF'] = 'refs/heads/master'
        add_note(project, 'A feature')
        source = project.git('rev-parse', 'origin/master')
        project.environment['CONSUMER_FAILURE'] = 'push'
        expect { release(project, version: '0.2.0') }.to raise_error(/The service is unavailable/)
        %w[CONSUMER_FAILURE RELEASE_TEST_FAILURES].each { |name| project.environment.delete(name) }
        project.environment['SOURCE_REF'] = 'refs/heads/0-1-stable'
        release(project, version: '0.1.1', from: 'origin/0-1-stable')
        project.environment['SOURCE_REF'] = 'refs/heads/master'
        merge_maintenance(project, method)
        release(project, version: '0.2.0', from: source)
        expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.1\nv0.2.0")
      end
    end

    it "refuses a commit from before a merge with #{method}, also after a maintenance release reached the branch", :aggregate_failures do
      with_release_project do |project|
        write_project(project)
        project.environment['CONSUMER_BRANCHES'] = 'master 0-1-stable'
        release(project)
        commit(project, 'A later change')
        source = project.git('rev-parse', 'origin/master')
        merge(project, method)
        refused = /commit #{source} does not include the merge of the last release 0\.1\.0 into master/
        expect { release(project, version: '0.2.0', from: source) }.to raise_error(refused)
        add_note_on(project, '0-1-stable', 'v0.1.0')
        release(project, version: '0.1.1', from: 'origin/0-1-stable')
        project.environment['SOURCE_REF'] = 'refs/heads/master'
        merge_maintenance(project, method)
        expect { release(project, version: '0.2.0', from: source) }.to raise_error(refused)
        expect(remote(project, 'tag')).to eq("v0.1.0\nv0.1.1")
      end
    end
  end

  it 'refuses a new release from a commit before a release that was pushed to the branch' do
    with_release_project do |project|
      source = write_project(project)
      project.environment['CONSUMER_BRANCH_UPDATES'] = 'push'
      release(project, version: '0.1.0')
      project.environment['CONSUMER_BRANCH_UPDATES'] = 'pull_request'
      expect { release(project, version: '0.2.0', from: source) }.to raise_error(/does not include the merge of the last release 0\.1\.0/)
    end
  end

  it 'needs a pull request into the branch when the merge commit is not known', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.environment['CONSUMER_BRANCHES'] = 'master 0-1-stable'
      release(project)
      merge(project, :squash)
      add_note_on(project, '0-1-stable', 'origin/master')
      [nil, 'f' * 40].each do |commit|
        change_pull_request(project, merge_commit: commit)
        expect { release(project, version: '0.1.1', from: 'origin/0-1-stable') }.to raise_error(/does not go to 0-1-stable/)
      end
    end
  end

  it 'needs no pull request when the tag is already merged' do
    with_release_project do |project|
      write_project(project)
      release(project)
      File.write(pull_requests_path(project), '[]')
      checkout(project)
      project.git('merge', '--quiet', 'v0.1.0')
      project.git('push', '--quiet', 'origin', 'master')
      add_note(project, 'A repair.')
      release(project, version: '0.2.0')
      expect(remote(project, 'tag')).to eq("v0.1.0\nv0.2.0")
    end
  end

  it 'opens the pull request on a later day when it failed after publication, and warns about a moved changelog', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      project.environment.update('CONSUMER_NOW' => '1767225600', 'GIT_COMMITTER_DATE' => '1767225600 +0000')
      failing(project, 'commit_next') { expect { release(project) }.to raise_error(/The service is unavailable/) }
      tagged = remote(project, 'rev-parse', 'v0.1.0')
      add_note(project, 'A repair.')
      project.environment.update('CONSUMER_NOW' => '1767484800', 'GIT_COMMITTER_DATE' => '1767484800 +0000')
      release(project, from: source)

      expect(remote(project, 'rev-parse', 'v0.1.0', 'release/v0.1.0^')).to eq("#{tagged}\n#{tagged}")
      expect(project.remote_file('v0.1.0', 'CHANGELOG.md')).to include('## [0.1.0] - 2026-01-01')
      expect(pull_requests(project).first.fetch('body')).to include("> [!WARNING]\n> `CHANGELOG.md` changed on `master` after the source commit")
    end
  end

  it 'leaves an existing pull request alone when a release runs again', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      release(project)
      branch = remote(project, 'rev-parse', 'release/v0.1.0')
      %w[open closed merged].each do |state|
        change_pull_request(project, state: state)
        release(project, from: source)
        expect(pull_requests(project).map { |item| item.fetch('state') }).to eq([state])
        expect(JSON.parse(File.read(project.environment.fetch('RELEASE_STATE_FILE'))).fetch('next_version')).to eq('0.1.1')
      end
      expect(remote(project, 'rev-parse', 'release/v0.1.0')).to eq(branch)
    end
  end

  it 'reuses a branch that an earlier run pushed, and refuses one with other commits', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      release(project)
      branch = remote(project, 'rev-parse', 'release/v0.1.0')
      File.write(pull_requests_path(project), '[]')
      release(project, from: source)
      expect(pull_requests(project).size).to eq(1)
      expect(remote(project, 'rev-parse', 'release/v0.1.0')).to eq(branch)

      File.write(pull_requests_path(project), '[]')
      remote(project, 'update-ref', 'refs/heads/release/v0.1.0', commit(project, 'A stray change'))
      expect { release(project, from: source) }.to raise_error(%r{Release 0\.1\.0 is published, but its pull request could not be opened: the branch release/v0\.1\.0 has commits that this release did not make})
      expect(pull_requests(project)).to eq([])
    end
  end

  it 'stops before any edit when the branch of the pull request exists before the release', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      project.git('push', '--quiet', 'origin', 'HEAD:refs/heads/release/v0.1.0')
      expect { release(project) }.to raise_error(%r{the branch release/v0\.1\.0 exists, but 0\.1\.0 is not released; delete the branch before the release})
      expect(remote(project, 'tag')).to eq('')
    end
  end

  it 'reports a host that fails, and finishes on the next run', :aggregate_failures do
    with_release_project do |project|
      source = write_project(project)
      failing(project, 'host') { expect { release(project) }.to raise_error(/The service is unavailable/) }
      block_pull_requests(project) { expect { release(project, from: source) }.to raise_error(/Release 0\.1\.0 is published, but its pull request could not be opened/) }
      release(project, from: source)
      expect(pull_requests(project).size).to eq(1)
    end
  end

  it 'opens the pull request of a semantic release, whose commits are not changes to release', :aggregate_failures do
    with_release_project do |project|
      project.environment['CONSUMER_SEMANTIC'] = 'yes'
      write_project(project, version: '0.0.0')
      commit(project, 'feat: Add a feature')
      release(project)
      expect(remote(project, 'rev-parse', 'release/v1.0.0')).to eq(remote(project, 'rev-parse', 'v1.0.0'))
      merge(project, :squash, 'release/v1.0.0')
      expect { release(project) }.to raise_error(/Nothing to release/)
      commit(project, 'fix: Repair it')
      release(project)
      expect(remote(project, 'tag')).to eq("v1.0.0\nv1.0.1")
      expect(project.remote_file('v1.0.1', 'CHANGELOG.md')).not_to include('Release 1.0.0')
    end
  end

  it 'stops a channel build while the pull request is open, and builds on the next version after it', :aggregate_failures do
    with_release_project do |project|
      write_project(project)
      release(project, version: 'next')
      expect(pull_requests(project)).to eq([])
      release(project)
      commit(project, 'A later change')
      expect { release(project, version: 'next') }.to raise_error(/version 0\.1\.0 is already released as v0\.1\.0.*merge the pull request of that release first/)
      commit(project, 'Raise the version', 'lib/example/version.rb', "module Example\n  VERSION = '0.2.0'\nend\n")
      expect { release(project, version: 'next') }.to raise_error(%r{is still open: https://example\.com/pull/1; merge it before the next prerelease channel build})
    end
  end
end
