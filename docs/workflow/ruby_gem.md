# `RubyGemRelease::Workflow::RubyGem`

`Workflow::RubyGem` installs the standard gem release tasks through [`Tasks`](../tasks.md). Only `version:` and `changelog:` are required. See [Usage](../../README.md#usage) for the minimal setup or [Detailed Usage](../usage.md) for manual callbacks.

## Version

The required `version:` object implements `read`, `set!(value)`, and `increment!(from:)`; construction fails if any is missing. The next version is always calculated from `release.version`, so a rerun writes the same value.

## Next Version

Optional `next_version:` picks the part to increment for the next development version: `:patch` (default), `:minor`, or `:major`, as a Symbol or String. For example, `next_version: :minor` starts `1.3.0` after releasing `1.2.0` or `1.2.1`.

## References

Optional `version_references:` and `release_references:` update other files that name the version. Each maps file paths or `Dir.glob` patterns to arrays of regular expressions that capture the version as `version`:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  version_references: { 'package.json' => [/"version": "(?<version>[^"]+)"/] },
  release_references: { 'README.md' => [/gem 'example', '~> (?<version>[^']+)'/] }
).install_tasks
```

- `version_references` hold the version of the package itself, such as `package.json` for a JavaScript package in the same repository. Preparation sets them to the release version in the release commit, and the bump sets them to the next version.
- `release_references` point at the latest release, such as an installation snippet in a README. Preparation sets them to the release version only.

Every pattern must match in its file, or in at least one file of its glob, and a missing literal file fails. So a stale pattern stops preparation or the bump instead of being skipped. All files are read and checked before any is written. Edits are staged with the other preparation edits, so the release commit includes them. [`Workflow::SemanticRubyGem`](semantic_ruby_gem.md) accepts the same keywords; without `bump: true`, version references change only in the release commit. See [`Version::ReferenceSet`](../version/reference_set.md).

## Branches

Optional `branches:` lists the exact names of the branches a release may run from. Without it, releases run only from the default branch. Use it to release patches from a maintenance branch:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  branches: ['master', '1-2-stable']
).install_tasks
```

Names are not patterns. The list replaces the default, so include the default branch to keep releasing from it. A run from any other ref fails at capture, before anything changes.

A release from a listed branch works the same way as one from the default branch, on that branch:

- The release commit, the tag, and the next development version are pushed to that branch. The default branch is not touched.
- The checkout must be at the tip of that branch, and the release stops if that branch moves.
- [Preflight](../tasks.md#workflow-credentials) checks push access and repository rules for that branch.
- The default hosting creates the GitHub Release with `latest: false`, so a patch to an older line never replaces the latest release. Pass your own `hosting:` to decide differently.

The branch needs its own copy of the release workflow file and this Rakefile. Start it from the `Prepare next development iteration` commit that follows the release tag, so the version and changelog are ready for the next patch; otherwise pass the `version` input. Dispatch from the branch, for example with `gh workflow run release.yml --ref 1-2-stable`. If the `release` environment limits deployment branches, allow the branch there.

[`Workflow::SemanticRubyGem`](semantic_ruby_gem.md) does not accept `branches:`. To publish a tag you signed yourself without any commits or pushes, use the [reviewed workflow](reviewed_ruby_gem.md).

`:patch` calls `increment!(from:)`; the others call `increment!(from:, part:)`, which [`RubyConstant`](../version/ruby_constant.md), [`PlainText`](../version/plain_text.md), and [`References`](../version/references.md) support. Construction fails for other values, or for `:minor` and `:major` when your `increment!` does not accept `part:`.

## Prereleases

A version with a RubyGems prerelease suffix, such as `1.2.0.rc1` or `1.2.0.beta.2`, releases a prerelease. Set it in the version file, or pass it as the `version` input. Use RubyGems syntax with dots. The suffix's first segment starts with a letter, followed by letters and digits. Each later segment is like it, or a number without leading zeros. A hyphenated version such as `1.2.0-rc.1` fails at capture, because RubyGems would publish it as `1.2.0.pre.rc.1`.

A prerelease runs the same steps as any release:

- RubyGems publishes it as a prerelease, so `gem install` and version requirements skip it unless asked with `--pre` or an explicit version.
- The default hosting marks the GitHub Release as a prerelease and never as latest, whatever `latest:` says.
- The changelog gets its own heading for it, such as `## 1.2.0.rc1 (2026/12/19)`. The Next section continues after it.
- `release_references` keep pointing at the latest stable release. `version_references` follow the prerelease.
- With [`RubyConstant`](../version/ruby_constant.md#increment) or [`PlainText`](../version/plain_text.md), the next development version is the next prerelease, such as `1.2.0.rc2`, whatever `next_version:` says. Your own `increment!` receives the prerelease as `from:`.

To release the final version, set the version to `1.2.0`, for example with the `version` input. The changelog replaces the Next heading with it as usual. The next development version after it follows `next_version:` again. [GitHub generated release notes](../changelog/github_release_notes.md) start at the highest stable tag below the version. So the notes of `1.2.0.rc2` repeat those of `1.2.0.rc1`, and the final notes cover every prerelease.

## Changelog

The required `changelog:` object implements `release!(release)` and `prepare_next!(release)`. Choose [`KeepAChangelog`](../changelog/keep_a_changelog.md) or [`Intridea`](../changelog/intridea.md). Set `changelog: nil` to skip changelog updates; the version is still incremented.

A changelog that also implements `generate_notes(release, source_commit:)`, such as [`GitHubReleaseNotes`](../changelog/github_release_notes.md), supplies release notes instead of editing a file. Preparation calls it once before any edit and saves the notes in the [release state](../execution_context.md#state). Publication and reruns with that state reuse them and never generate again. Publication fails if the state has no notes, or has notes but the changelog does not generate them.

Default validation passes when the changelog has pending notes (`pending?`) or already has this version's section (`released?(release.version)`), so reruns work. It always passes with `changelog: nil` or a changelog that generates notes. A custom changelog must implement both queries, or you pass `validate: ->(ctx) { ... }`, which must raise on invalid state; returning `false` also fails. Calling `release!` directly fails on empty notes unless the version already has a release heading.

## Package

Optional `package:` defaults to [`Package::RubyGem`](../package/ruby_gem.md), which reads versions and builds reproducible gems. A custom package implements `version`, `build!(release)`, `artifact(release)`, and `built?(release)`; `gemspec` is optional.

## Destination

Optional `destination:` defaults to [`Destination::RubyGems`](../destination/ruby_gems.md). A registry destination implements `authenticate!(provider:)`, `published?(release, package:)`, `publish!(release, package:)`, and `authentication`. Subclass [`Destination`](../destination.md) for a default authentication hook that keeps existing credentials.

The same package and destination are used to check the prepared version and to publish, so a custom destination replaces the RubyGems checks and authentication. It must publish the exact built archive and raise on failure, so the Git push does not happen.

## Git

Optional `git:` defaults to [`SourceControl::Git`](../source_control/git.md) in the provider's directory and checked-out branch. A custom object implements `stage_changes!` (yielding to the file edits), `commit!`, `tag!`, `push!`, and `commit_next!`. With a changelog that generates notes, `tag!` also takes `notes:`, and an object that implements `tag_commit(version)` and `release_notes(version)` lets reruns read the notes from the tag. Capture configures and checks Git in the checkout; installing tasks changes no Git configuration.

## Execution Provider

Optional `provider:` defaults to [`ExecutionProvider.current`](../execution_provider.md). It supplies inputs, passes values between steps, builds execution contexts, and provides temporary storage and platform authentication. It does not choose hosting or the registry. No GitLab provider is included.

## Hosting

Optional `hosting:` defaults to [`Hosting::GitHubRelease`](../hosting/github_release.md). A custom object implements `publish!(release, package:)`, which must be safe to repeat. Set `hosting: nil` to skip hosted releases while still publishing the gem and pushing to Git.

The hosted release uses the release's own notes when it has them, as semantic releases and generated notes do. Otherwise it uses `changelog.notes(version)`, which both built-in formats implement. These notes are read before anything is published, so a missing or empty section fails before the gem is pushed. Without `notes`, or with `changelog: nil`, the platform generates the notes.

## Assets

Optional `assets:` takes a [`RubyGemRelease::Assets`](../assets.md) object, or any object that implements `build!(release, name:, reserved:)`, `artifacts(release)`, and `package_command`. Its package command builds project files on the release commit, after the gem and before the tag, and the hosted release attaches them with an inventory. A `package_command` is required unless `download:` is set. [`Workflow::SemanticRubyGem`](semantic_ruby_gem.md) accepts the same keyword.

## Download

Optional `download:` takes an array of [`RubyGemRelease::Download`](../download.md) entries: `Download::Artifact`, `Download::ReleaseAsset`, or `Download::URL`, or a `RubyGemRelease::Downloads` object with its own fetcher. It downloads artifacts of the current run, assets of a published release, or pinned HTTPS files after the release commit and before the gem and assets are built.

## Install Tasks

`install_tasks` registers the release tasks without running them or changing files. Use it instead of `Tasks.install` with manual callbacks, never both. A release runs these steps:

1. Preparation applies an explicit version, if given, and updates the changelog.
2. In Actions, a checkpoint commits, makes any [downloads](../download.md), builds the gem and any [assets](../assets.md), and tags, then the artifacts are saved.
3. Publication authenticates if needed, repeats the commit, build, and tag, checks the rebuilt files against any [build provenance attestation](../actions/release.md#build-provenance), publishes the package, pushes the release commit and tag, and creates the hosted release with any assets.
4. The next development version is prepared, committed, and pushed.

Optional `success:` and `failure:` callbacks send notifications. `success` receives an execution context after the next version is pushed. `failure` receives a `RubyGemRelease::ReleaseFailure`, which may have no release after an early failure. A failure callback never makes a failed run succeed.

`attestation_subjects(release)` returns the paths of every file the release publishes: the package archives, then any assets and their inventory. `release:workflow:attestation_subjects` lists them, so a custom workflow must implement it to use `attestations`.

Contexts expose the workflow as `ctx.workflow`. Each process rebuilds it from the Rakefile.

## Lifecycle Hooks

Use `before(stage)` and `after(stage)` hooks to add checks or file edits without replacing callbacks. See the [hook guide](hooks.md).

## Errors

Any error stops the release. The default objects keep concurrency checks, artifact verification, recovery bundles, and build-before-tag order. If you replace an operation, keep the publication order and publish the exact built artifact.
