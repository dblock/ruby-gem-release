# Detailed Usage

Set up and run a release with [Usage](../README.md#usage). This page covers what to change after that.

| To                                            | Use                                                |
| ---                                           | ---                                                |
| Commit, publish, and bump the version         | [Standard workflow](workflow/ruby_gem.md)          |
| Pick the version from commits                 | [Semantic workflow](workflow/semantic_ruby_gem.md) |
| Publish a signed tag that is already reviewed | [Reviewed workflow](workflow/reviewed_ruby_gem.md) |
| Release patches from a maintenance branch     | [`branches:`](workflow/ruby_gem.md#branches)       |
| Keep settings in `rgr.json`                   | [Configuration file](configuration.md)             |
| Write your own release steps                  | [Custom Callbacks](#custom-callbacks)              |

## Project Files

The version lives in a file such as `lib/example/version.rb`:

```ruby
# frozen_string_literal: true

module Example
  VERSION = '0.1.0'
end
```

Pick the changelog class for your format. Ruby code does not detect it.

- [`KeepAChangelog`](changelogs.md) for `[Unreleased]` sections, as in [this sample](../examples/keep_a_changelog/CHANGELOG.md).
- [`Intridea`](changelogs.md) for `Next` headings.
- [`GitHubReleaseNotes`](changelogs.md) for GitHub's notes from merged pull requests, without a changelog file.

## Standard Workflow

Add `ruby-gem-release` to your development dependencies. For a Markdown changelog, also add `commonmarker ~> 2.10`. On JRuby, use `changelog: nil` or your own changelog class. Then add to your `Rakefile`:

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/changelog'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new
).install_tasks
```

A release validates, updates the version file and changelog, publishes the gem, pushes the release commit and tag, creates the GitHub Release, and bumps the patch version. See the [release order](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#release-order) and [`next_version:`](workflow/ruby_gem.md#next-version).

The gem is built from `GEMSPEC_PATH` or the only gemspec in the root. The repository, branch, and artifact directory come from the checkout and workflow. Missing or ambiguous choices fail.

- **Version.** A release uses the version in the repository. The optional `version` input replaces it, and is written with the version object's `set!`. Custom preparation callbacks must write it themselves.
- **Validation.** `release:validate` checks the files after they are edited, and fails unless the changelog has pending notes or a heading for this version. A release that fails before its commit [restores the edited files](actions/release.md#failed-releases). This applies with an explicit version too. Without a changelog, or with generated notes, it passes. Replace it with a `validate:` lambda that raises or returns `false` on failure.
- **Notifications.** Pass `success:` and `failure:` lambdas to `Workflow::RubyGem.new`. See [Success and Failure](tasks.md#success-and-failure).
- **Hooks.** Add checks or file edits with [lifecycle hooks](workflow/hooks.md).
- **Testing.** Run your real workflow in a throwaway repository with [`ruby-gem-release/rspec`](testing.md).

### Bundler Release Tasks

`bundler/gem_tasks` and `Bundler::GemHelper.install_tasks` add `rake release`, which builds, tags, pushes, and publishes from your machine with your own RubyGems credentials. To make the workflow the only way to release, replace it and its two helpers after Bundler installs them:

```ruby
%w[release release:rubygem_push release:source_control_push].each do |name|
  Rake::Task[name].clear
  task(name) { abort "#{name} is disabled; releases run through GitHub Actions" }
end
```

`clear` also removes their prerequisites, so nothing is built or tagged before the task aborts. The Bundler `build` and `install` tasks and this gem's `release:*` tasks still work.

## Object Overrides

Replace `package:`, `publisher:`, `git:`, `host:`, or `provider:` and keep the same steps. For example, publish to RubyGems without a GitHub Release:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  host: nil
).install_tasks
```

`version:` and `changelog:` are both required. With `changelog: nil`, version bumps and publication still run.

## Custom Callbacks

Write callbacks only when you need different release steps. For smaller changes, use [lifecycle hooks](workflow/hooks.md), which custom callbacks do not get. Install the tasks once, and keep this order:

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/release_host/github'
require 'ruby-gem-release/package/ruby_gem'
require 'ruby-gem-release/publisher/ruby_gems'
require 'ruby-gem-release/source_control/git'

provider = RubyGemRelease::ExecutionProvider.current
package = RubyGemRelease::Package::RubyGem.new(directory: provider.directory)
publisher = RubyGemRelease::Publisher::RubyGems.new
version = RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION')
changelog = RubyGemRelease::Changelog::KeepAChangelog.new
git = RubyGemRelease::SourceControl::Git.new(directory: provider.directory)
github = RubyGemRelease::ReleaseHost::GitHub.new
workflow = RubyGemRelease::Workflow::RubyGem.new(version: version, changelog: changelog, package: package, publisher: publisher,
                                                 git: git, host: github, provider: provider)
RubyGemRelease::Tasks.install(workflow: workflow, package: package, publisher: publisher, provider: provider) do |tasks|
  tasks.validate { |ctx| changelog.released?(ctx.release.version) || changelog.pending? }
  tasks.prepare do |ctx|
    release = ctx.release
    git.stage_release! do
      version.set!(release.version) unless provider.fetch('INPUT_VERSION', '').empty?
      changelog.release!(release.with_version(version.read))
    end
  end
  tasks.publish do |ctx|
    release = ctx.release
    workflow.preserve!(ctx)
    publisher.publish!(release, package: package)
    git.push!(release)
    github.publish!(release, package: package)
    publisher.verify_visible!(release, package: package)
  end
  tasks.bump do |ctx|
    release = ctx.release
    next_release = nil
    git.stage_changes! do
      next_release = release.with_next_version(version.increment!(from: release.version))
      changelog.next!(next_release)
    end
    git.commit_next!(next_release)
    git.push!
    ctx.record_next_version!(next_release.next_version)
  end
  tasks.success { |ctx| puts "Published #{ctx.release.version}" }
  tasks.failure do |failure|
    version = failure.context.release&.version || 'version unavailable'
    error = failure.error&.original_class || 'details unavailable'
    warn "Release failed during #{failure.phase} for #{version}: #{error}"
  end
end
```

- Callbacks receive a [`ReleaseHookContext`](execution.md) with an immutable [`Release`](release.md). Version changes return a copy.
- [`Tasks`](tasks.md) does not edit files. Your callbacks do.
- Wrap preparation edits in `git.stage_release!`, so that a failure before the release commit restores them. Files changed by a custom `prepare-command` are staged before tests run.
- Publication never stages files. Later changes fail the release instead of entering the commit.
- Call `record_next_version!` only after the next-version commit is pushed.
- Pass `workflow:`, so that `preserve!` can build and save artifacts before publication.
- To use `attestations`, [check them](workflow/ruby_gem.md#custom-attestation-checks) after `preserve!` and before publishing.
- Make every step [safe to rerun](../RELEASING.md#verify-and-recover). An existing gem counts as published only if its checksum matches.
- Never overwrite a published version or move a release tag.

## Configuration

The [workflow reference](actions/release.md) lists every Actions input, default, permission, and command override. Pin a release tag or commit, not `master`. The reference below lists the Ruby objects.

### GitHub Actions Workflow

- [`Workflow::Environment`](workflow/environment.md): records release settings at the start and checks the prepared version.
- [`Workflow::RubyGemsCredentials`](workflow/ruby_gems_credentials.md): RubyGems Trusted Publishing login.

### Version Objects

A version object implements `read`, `set!(value)`, and `increment!(from:)`. Write your own for other formats.

- [`Version::RubyConstant`](versions.md): a version in a Ruby constant, updated without running the file.
- [`Version::PlainText`](versions.md): a version in a plain text file, such as `VERSION`.
- [`Version::References`](versions.md): also updates version references in other files to the released version during the next development bump.
- [`Version::ReferenceSet`](versions.md): the files behind `version_references:` and `release_references:`.

### Release Callbacks

An unregistered callback does nothing, and an exception fails the task. Callbacks run with release credentials, so use only trusted code.

- [`Tasks`](tasks.md): registers callbacks and their Rake tasks.
- [`ReleaseHookContext`](execution.md): release data, steps, the workflow, and run details.
- [`ExecutionProvider`](execution.md): access to the CI platform.
- [`Release`](release.md): the immutable version and date of a release.

### Changelog Objects

- [`Changelog::KeepAChangelog`, `Intridea`, `Base`, and `GitHubReleaseNotes`](changelogs.md).
- [`Changelog::Generated`](workflow/semantic_ruby_gem.md#notes-and-changelog): sections from the notes of semantic releases.

### Package Objects

- [`Package::RubyGem` and collections](packages.md): read gem metadata, build, and verify.

### Publisher Objects

- [`Publisher` and `Publisher::RubyGems`](publisher.md): publish the built gem. A custom publisher brings its own version checks, uploads, and credentials.

### Source Control Objects

- [`SourceControl::Git`](source_control/git.md): commits, tags, recovery bundles, branch checks, and pushes.

### Release Host Objects

Set `host: nil`, or leave out the release host call in custom callbacks, to skip the GitHub Release.

- [`ReleaseHost::GitHub`](release_host/github.md): the GitHub Release with notes and the gem.
- [`Assets`](assets.md): project-built files attached next to the gem.
- [`Download`](download.md): files built elsewhere, downloaded before the build.
