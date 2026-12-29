# `RubyGemRelease::Tasks`

`Tasks` turns release callbacks into Rake tasks. The [standard workflow](workflow/ruby_gem.md) does this for you. Use `Tasks` directly only to [write your own callbacks](usage.md#custom-callbacks).

```ruby
RubyGemRelease::Tasks.install(workflow: workflow) do |tasks|
  tasks.validate { |ctx| changelog.released?(ctx.release.version) || changelog.pending? }
  tasks.publish { |ctx| publish(ctx) }
end
```

`Tasks.install` takes optional arguments:

- `workflow:`: the configured workflow. Required on Actions, where its `preserve!` builds, tags, and preserves the release before publication.
- `package:`: found automatically when omitted.
- `publisher:`: RubyGems by default.
- `provider:`: the [execution provider](execution.md), detected automatically.

Pass the same package and publisher that your publication callbacks use, so that version checks and authentication agree.

## Install

Each callback takes a block and can be registered only once. Without a block, validation passes and the other callback tasks do nothing. An exception fails the task. Callbacks run with release permissions, so use only trusted code.

Custom callbacks replace task behavior and do not get [lifecycle hooks](workflow/hooks.md). `Tasks` also installs `release:trust:add` and `release:trust:list`, which [set up trusted publishing](trusted_publishing.md).

Callbacks receive a [`ReleaseHookContext`](execution.md). Its `ctx.release` is an immutable [`Release`](release.md). Step statuses and run details exist only on Actions.

Every run calls your callbacks again, with no saved progress, so make them [safe to rerun](../RELEASING.md#verify-and-recover). Required environment values must hold valid versions and a `YYYY-MM-DD` date. Missing values fail.

## Validate

`release:validate` calls `tasks.validate`. The workflows run it after `release:prepare`, so it checks the edited files, and it must not change them. Raise or return `false` to fail. Any other result, even `nil`, passes. A failure reaches the failure callback with phase `validate`. There is no "skip" result.

```ruby
tasks.validate { |ctx| changelog.released?(ctx.release.version) || changelog.pending? }
```

A workflow's edited files are restored when a release task fails before the release commit. In a custom pipeline, run `release:workflow:restore` after a failure of any other command.

## Prepare

`release:prepare` calls `tasks.prepare` to edit files before validation and tests:

- `ctx.release.version` is `INPUT_VERSION` if set, otherwise `RELEASE_FINISH_VERSION` if set, otherwise the starting gemspec version.
- `ctx.release.gemspec_version` is always the starting gemspec version.
- `ctx.release.next_version` is `nil`.

The task reads optional `INPUT_VERSION`, `GEMSPEC_VERSION`, and `RELEASE_DATE`, and checks the selected version. It never writes the version file. Apply the version with your version object's `set!`, then pass `ctx.release.with_version(version.read)` to the changelog.

## Publish

`release:publish` calls `tasks.publish`, before `bump`. It first authenticates through the publisher, unless the exact package is already published, or the release [goes only to GitHub](workflow/ruby_gem.md#github-only-releases). Without a callback, nothing is authenticated or published. See the [full example](usage.md#custom-callbacks).

## Bump

`release:bump` calls `tasks.bump` to start the next development version. It reads `RELEASE_VERSION`, `GEMSPEC_VERSION`, and `RELEASE_DATE`, and changes no version itself. Compute the next version from the published one, so that a rerun writes the same value:

```ruby
next_release = ctx.release.with_next_version(version.increment!(from: ctx.release.version))
```

Then update the changelog, call `git.commit_next!(next_release)` and `git.push!`, and record it with `ctx.record_next_version!(next_release.next_version)`.

With `branch_updates: :pull_request`, the standard workflow makes the commit but does not push it to the branch. It pushes a `release/` branch and opens the [release pull request](workflow/ruby_gem.md#releases-through-pull-requests).

## Success and Failure

`release:success` calls `tasks.success` after publication and the next development version succeed. Its context has the published release and the recorded next version.

`release:failure` calls `tasks.failure` when a release fails after Ruby and Bundler are set up. It receives a `RubyGemRelease::ReleaseFailure`:

- `phase`: the ID of the failed Actions step, such as `publish`, or `unknown`. It differs from `failure.context.step.id`, which is the failure callback's own step. When several steps fail, the one with a Ruby exception is reported.
- `error`: the original exception class name, message, and backtrace (`RubyGemRelease::ReleaseFailure::CapturedError`), or `nil` when only GitHub Actions reported the failure.
- `context`: an execution context. Its `release` can be `nil` after an early failure.

A failing failure callback still leaves the job failed. It cannot run if the job fails before Ruby setup, or if environment protection stops the job. To run other commands, override the workflow's `success-command` or `failure-command` input.

## Workflow Credentials

The workflows run `release:workflow:preflight` after capture and before any edit, also in [dry runs](actions/release.md#dry-run). It runs no callback. See what [preflight](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#preflight) checks. In this library:

- Trusted Publishing is checked with [`RubyGemsCredentials#check!`](workflow/ruby_gems_credentials.md#check), using optional `RUBYGEMS_OWNER_ID`. Custom publishers, [GitHub-only releases](workflow/ruby_gem.md#github-only-releases), and channels that publish only to GitHub skip it.
- Push access and repository rules are checked on GitHub Actions only, for the release branch and the `vVERSION` tag. A [channel](workflow/ruby_gem.md#prerelease-channels) run checks only its tag, and reports it instead on a rerun that already pushed it.
- A [release through a pull request](workflow/ruby_gem.md#releases-through-pull-requests) checks its tag and its `release/` branch, that the job may open pull requests, and that the pull request of the last release is merged.
- A [tag-only release](workflow/ruby_gem.md#tag-only-releases) checks its tag and not the branch, and that the changelog has a dated section for the version. A semantic release does not know its version yet, so it checks the tag `v0.0.0-preflight` and floating tags such as `v0`.
- A [reviewed release](workflow/reviewed_ruby_gem.md) pushes nothing, so only the access to create its GitHub Release is checked.
- With [floating tags](workflow/ruby_gem.md#floating-tags), a tag ruleset that blocks creating or updating them fails the check.

`release:workflow:credentials` logs in to RubyGems for [custom publication commands](workflow/ruby_gems_credentials.md#custom-publication-commands). `release:publish` authenticates by itself.
