# Reviewed Ruby Gem Workflow

`Workflow::ReviewedRubyGem` publishes a signed tag that already exists on the remote, after the release changes are merged. It validates, tests, saves artifacts, publishes, and notifies. It never edits files, commits, tags, pushes, or bumps the version. See [reviewed releases](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#reviewed-releases).

```ruby
require 'ruby-gem-release/workflow/reviewed_ruby_gem'
require 'ruby-gem-release/changelog/notes'

provider = RubyGemRelease::ExecutionProvider.current
package = RubyGemRelease::Package::RubyGem.new(directory: provider.directory)
RubyGemRelease::Workflow::ReviewedRubyGem.new(
  package: package,
  branches: ['master', '7-2-stable'],
  notes: RubyGemRelease::Changelog::Notes.new,
  host: RubyGemRelease::ReleaseHost::GitHub.new(latest: false),
  provider: provider
).install_tasks
```

## Source Guards

Configure trusted GPG or SSH signers on the runner first. The release fails unless:

- the ref is one of the exact branch names in `branches:` (required, not patterns);
- the checkout is clean and at the remote branch tip;
- the package version matches the release version;
- the tag `vVERSION` points at the checkout commit, and the remote has the same tag object;
- `git verify-tag` succeeds.

Lightweight, unsigned, missing, conflicting, or untrusted tags fail. No option skips signature verification. A valid signature does not prove review, so put your review, maintainer, backport, or release-note policies in `validate:` or [lifecycle hooks](hooks.md). Protect the `release` environment and limit its deployment branches.

## Differences from the Standard Workflow

- `release:prepare` only verifies the source, and `release:bump` does nothing.
- [Preflight](../tasks.md#workflow-credentials) checks no push access or rules of the branch and tag, only the `contents: write` that creates the GitHub Release. With `host: nil`, it does not check that either.
- There are no `version:` or `changelog:` arguments.
- Build hooks must leave the checkout clean.
- It always publishes to RubyGems.
- [Prerelease channels](ruby_gem.md#workflows-with-channels) and floating tags are not supported.
- The [`commit` input](../actions/release.md#release-an-earlier-commit) is refused. The release starts at the head of its branch.
- A signed tag such as `v1.2.0.rc1` publishes a [prerelease](ruby_gem.md#prereleases) when the package version matches.

Optional arguments:

- `notes:`: a [read-only notes reader](../changelogs.md). Invalid or empty notes fail validation before anything is published.
- `download:`: [downloads](../download.md), made on the tagged commit before the build.
- `assets:`: [release assets](../assets.md), built on the tagged commit after the gem. The package command must leave the checkout clean.
- `sbom:`: the [SBOM](../assets.md#sbom), generated or built on the tagged commit too.

## Package Sets and Retained Inputs

To publish Ruby and Java gems together, pass a [package collection](../packages.md) as `package:`. Packages built during the release need separate directories. Prebuilt packages need explicit paths, reviewed SHA-256 digests, and expected identities, and are verified, not rebuilt. A [content audit](../packages.md#content-audit) checks archive contents against the Git source.

The workflows accept two optional inputs for this:

- `prepare-artifacts-command`: a trusted command that runs after dependency setup and before capture.
- `artifacts`: extra newline-separated paths to save before publication.

```yaml
with:
  ruby-version: '4.0'
  prepare-artifacts-command: gh run download 123456 --name verified-gems --dir "$RUNNER_TEMP/reviewed"
  artifacts: |
    ${{ runner.temp }}/reviewed/*.gem
    ${{ runner.temp }}/reviewed/*.json
```

- Name a run ID and artifact you reviewed. Do not pick the latest successful build.
- Download outside the checkout, so that it stays clean. The caller needs `actions: read`.
- For platform gems built by earlier jobs of the same run, use [`download:`](../download.md#prebuilt-platform-gems) instead.
- `release.gem`, `release.json`, and `release.bundle` are always saved. A collection may produce only its member archives and the bundle, so list every member archive and its reviewed manifest in `artifacts`.
- The Rakefile loads after `prepare-artifacts-command`, and its digests and audit policy still decide what is accepted.
