# `RubyGemRelease::Workflow::RubyGem`

`Workflow::RubyGem` installs the standard gem release tasks through [`Tasks`](../tasks.md). Only `version:` and `changelog:` are required. See [Usage](../../README.md#usage) for the minimal setup or [Detailed Usage](../usage.md) for manual callbacks.

## Version

The required `version:` object implements `read`, `set!(value)`, and `increment!(from:)`; construction fails if any is missing. The next version is always calculated from `release.version`, so a rerun writes the same value.

## Next Version

Optional `next_version:` picks the part to increment for the next development version: `:patch` (default), `:minor`, or `:major`, as a Symbol or String. For example, `next_version: :minor` starts `1.3.0` after releasing `1.2.0` or `1.2.1`.

`next_version: nil` skips the next development version, and the [semantic workflow](semantic_ruby_gem.md#development-iterations) defaults to it. The release then ends at the release commit, with no change to the version file or the changelog. Before the next release, set the new version yourself or enter it as the `version` input. A handwritten changelog also needs a new Next or Unreleased section for its notes. [Prerelease channels](#prerelease-channels) read the version file, so raise the version there after each release. [`Version::References`](../version/references.md) updates files only during the bump, so use `release_references:` instead.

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

Every pattern must match in its file, or in at least one file of its glob, and a missing literal file fails. So a stale pattern stops preparation or the bump instead of being skipped. All files are read and checked before any is written. Edits are staged with the other preparation edits, so the release commit includes them. [`Workflow::SemanticRubyGem`](semantic_ruby_gem.md) accepts the same keywords; when its `next_version:` is `nil`, version references change only in the release commit. See [`Version::ReferenceSet`](../version/reference_set.md).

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

## Prerelease Channels

Optional `channels:` declares prerelease channels, such as `next`, that publish a prerelease from each passing CI run of the default branch. They use the same release workflow as a real release. The `version` input selects the release: empty releases the version file, a version such as `1.2.0` releases that version, and a declared channel name such as `next` releases a build to that channel.

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  channels: { next: RubyGemRelease::Channel.new }
).install_tasks
```

Each key is a channel name, a Symbol or String, and each value is a `RubyGemRelease::Channel`. `Channel.new` takes `publish:`, the list of places each build goes: `:github`, the GitHub Release, and `:rubygems`, the registry. It defaults to `[:github]`, which needs hosting, so with `hosting: nil` a channel must use `publish: [:rubygems]`. See [Publishing Channel Gems](#publishing-channel-gems). `keep:` limits how many GitHub Releases the channel keeps. See [Keeping Channel Builds](#keeping-channel-builds).

A channel name uses lowercase letters, digits, and hyphens, and starts with a letter, so it never looks like a version. The hyphens become dots in the gem version, so each part between them must be nonempty, and a number must not have leading zeros. `major`, `minor`, and `patch` are reserved. A version input that starts with a letter but names no declared channel fails at capture and lists the declared channels.

### Channel Version and Tag

A channel release is the next stable version with the channel and a build number, `<version>-<channel>.<n>`. The version is the one in the version file, which is what the next real release would be. It must be stable, so a version such as `1.2.0.rc1` fails at capture. It must not be released yet: when its stable tag exists, the run fails until the next development iteration starts. The number is one more than the highest tag of the channel for that version, starting at 1, so gaps don't matter. Other channels, manual prereleases, and stable tags don't count.

The Git tag and the GitHub Release keep Semantic Versioning syntax. The gem uses RubyGems syntax: `.pre.` replaces the hyphen before the channel, and every hyphen in the channel name becomes a dot.

| Git Tag and GitHub Release | Gem Version            |
| ---                        | ---                    |
| `v0.2.0-next.14`           | `0.2.0.pre.next.14`    |
| `v0.2.0-next-gen.3`        | `0.2.0.pre.next.gen.3` |

RubyGems sorts `0.2.0.pre.next.14` below `0.2.0`, so the real release still supersedes every channel build. During a channel run, `INPUT_VERSION` holds the channel name, and `RELEASE_CHANNEL_VERSION` and later `RELEASE_VERSION` hold the gem version. A custom `prepare` command should use `RELEASE_CHANNEL_VERSION`.

### What a Channel Release Does

A channel run takes the same steps as a real release, with these differences:

- Preparation sets the version file and `version_references` to the channel version, in the working tree only. It never edits the changelog or `release_references`. Default validation does not ask for pending changelog notes.
- The checkpoint detaches the checkout and commits that change on a release commit whose parent is the CI commit, so no local branch moves. It builds the gem and any assets, and tags the release commit. Publication pushes only the tag, never a branch. There is no next development iteration, so nothing is committed back.
- The default branch may move on during the run. The release fails only if the CI commit is no longer on it.
- Tags never move. If another run pushed the same tag first, the push fails and names the tag; start a new run. If the stable version was released during the run, the tag is not pushed. A [concurrency group](#channel-caller-workflow) keeps runs from colliding.
- A run for a commit that already has a tag of the channel for the version reuses that tag's number. So a rerun reconciles the same prerelease like any [rerun](../../RELEASING.md#verify-and-recover), reusing matching assets and never replacing different ones. A run for an older commit that the newest build already includes fails instead of taking a higher number.
- The release notes come from a changelog that generates them, such as [`GitHubReleaseNotes`](../changelog/github_release_notes.md). Otherwise they list the subjects of the first-parent commits since the highest stable release tag, up to 250. The annotated tag keeps them, as it does generated notes.
- The default hosting creates a GitHub Release marked as a prerelease and never as latest. It attaches the same gem, [assets](../assets.md), and inventory as a real release, after any [downloads](../download.md) and [attestation](../actions/release.md#build-provenance).
- By default, the gem goes only to the GitHub Release. [Preflight](../tasks.md#workflow-credentials) checks push access to the tag and its rulesets, not the branch, and skips Trusted Publishing. On a rerun whose tag is already pushed, it reports the tag instead.

A channel run follows `branches:` like a real release, so it may also run from a listed maintenance branch, building that branch's next version.

### Publishing Channel Gems

`Channel.new(publish: %i[github rubygems])` also pushes each channel gem to RubyGems as a prerelease version. `gem install` and version requirements skip prerelease versions unless asked for with `--pre` or the exact version, so a channel gem never becomes the default. It authenticates with Trusted Publishing like a real release, and preflight checks it. `publish: [:rubygems]` publishes only to RubyGems, without a GitHub Release.

### Using Prerelease Builds

With `:rubygems` in `publish:`, users install the newest prerelease from RubyGems with `gem install example --pre`. In a Gemfile, a prerelease requirement allows prereleases from that version on, as well as later stable releases. An exact version pins one build:

```ruby
gem 'example', '>= 0.2.0.pre.next' # or '0.2.0.pre.next.14' for one build
```

Without it, the builds are only on GitHub. `releases/latest` skips prereleases, so find the newest build of the channel with `gh`, then download and install its gem:

```sh
tag=$(gh release list --repo owner/example --json tagName --jq '[.[].tagName | select(test("-next\\.[0-9]+$"))][0]')
gh release download "$tag" --repo owner/example --pattern '*.gem'
gem install ./example-*.gem
```

RubyGems versions are permanent: yanking only hides a version. So publishing every build to RubyGems adds a version for each passing commit, and nothing removes them. [Retention](#keeping-channel-builds) only cleans GitHub.

### Keeping Channel Builds

By default, every channel build is kept. `Channel.new(keep: 10)` keeps the newest 10 GitHub Releases of the channel. After each build is published, older ones are deleted with their tags. Builds rank by version, then by number. Two kinds of builds are always kept, so a few more than 10 may remain:

- The current build, even when it is not among the newest, such as on a rerun.
- The highest build of each version that is not released yet, because the next build of that version takes the number after it. So a build from a [maintenance branch](#branches) never reuses a number. Once the version is released, it goes like any other.

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  channels: { next: RubyGemRelease::Channel.new(keep: 10) }
).install_tasks
```

Only releases marked as prereleases, whose tags match the channel exactly, such as `v0.2.0-next.14`, are deleted, including drafts. Real releases, manual prereleases, and other channels are never touched. The release goes first, then its tag. A channel tag left without a release, for example after a failed tag deletion, is deleted on the next run by the same rules. A release or tag that is already gone is skipped. If the cleanup fails, the build is still published, and the run fails so that a rerun finishes the cleanup.

`keep:` needs `:github` in `publish:`, and the job needs `contents: write`. Tag rulesets must allow deleting channel tags; a ruleset that blocks it fails the cleanup. `keep:` works with [immutable releases](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases): GitHub lets a release be deleted, and then its tag. The tag name can never be used again, and channel numbering never reuses one. RubyGems versions stay.

### Channel Caller Workflow

Start the channel from a separate workflow that runs after CI passes on a push to the default branch. This `.github/workflows/next.yml` runs after the `Test` workflow:

```yaml
name: Next

on:
  workflow_run:
    workflows: [Test]
    types: [completed]
    branches: [main]

concurrency:
  group: next-${{ github.repository }}
  cancel-in-progress: false

jobs:
  next:
    if: ${{ github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.event == 'push' }}
    permissions:
      contents: write
      actions: read
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.11.0
    with:
      ruby-version: '3.4'
      version: next
```

- The reusable workflow checks out `github.event.workflow_run.head_sha` when the version names a channel, so it builds the commit that CI tested, not a later one. The composite action does the same. Both fail a channel run started by `workflow_run` unless that run was a push to this repository, so fork and pull request code never runs with release credentials. The workflow files treat a version that sorts at or after `a` as a channel, and Ruby then checks the name.
- `contents: write` pushes the tag, creates the GitHub Release, and deletes old builds with `keep:`, and `actions: read` verifies the [recovery artifact](../actions/release.md#recovery-artifacts). Add `id-token: write` when the channel publishes to `:rubygems`, and `id-token: write` and `attestations: write` with `attestations: build-provenance`.
- The concurrency group runs one build at a time. GitHub keeps only the newest waiting run in a group, so a burst of pushes releases the latest commit. The reusable workflow also queues channel runs in their own group, apart from real releases, so a waiting real release is never replaced by a channel run.
- The job runs in the `release` environment, so its protection rules apply to every build. Allow the default branch there. Required reviewers would have to approve each build.

### Workflows with Channels

Only `Workflow::RubyGem` supports channels, through either the reusable workflow or the composite action. The [reviewed workflow](reviewed_ruby_gem.md) publishes a tag you signed, and never creates tags or commits, so it rejects a channel version. [`Workflow::SemanticRubyGem`](semantic_ruby_gem.md) rejects `channels:` and a channel version, because its versions come from analyzing commits since the last stable tag.

## Floating Tags

A floating tag, such as `v1` or `v1.2`, always points at the latest stable release of its version line, so callers can pin `owner/action@v1`. It is off by default.

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: version,
  changelog: changelog,
  floating_tags: %i[major minor]
).install_tasks
```

`%i[major minor]` moves both tags, and `%i[major]` moves only `v1`. Releasing `1.2.3` moves `v1` and `v1.2` to its release commit, after the GitHub Release is published. [`Workflow::SemanticRubyGem`](semantic_ruby_gem.md) accepts the same keyword. The [reviewed workflow](reviewed_ruby_gem.md) never creates tags, so it does not.

- A tag moves only to the highest release tag of its line, and never goes back. A `1.0.4` released after `1.1.0` moves `v1.0` and leaves `v1`, even when `v1` does not exist yet.
- Prereleases, including [channel](#prerelease-channels) builds, move no tags.
- A rerun leaves tags that are already in place and moves the rest.
- Each push holds a lease on the value that was read. A tag moved meanwhile stops the run, and a rerun finishes it.
- A tag at a commit that has no release tag of its line, such as `v1.x.y` for `v1`, is never moved. Inspect it first.
- [Preflight](../tasks.md#workflow-credentials) fails when a tag ruleset blocks creating or updating these tags. Exclude them from such rulesets. It runs before a semantic release chooses its version, so it checks the tags of the current version only.
- Dropping `:minor` later leaves the `vX.Y` tags where they are.

A custom `git:` object must implement `move_floating_tags!(version, kinds)`.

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

Optional `hosting:` defaults to [`Hosting::GitHubRelease`](../hosting/github_release.md). A custom object implements `publish!(release, package:)`, which must be safe to repeat. A channel with `keep:` also needs `prune_prereleases!(channel:, keep:, current:)`. Set `hosting: nil` to skip hosted releases while still publishing the gem and pushing to Git.

## GitHub-Only Releases

Optional `publish:` lists where a release goes: `:github`, the GitHub Release, and `:rubygems`, RubyGems. It defaults to both. The earlier names `:hosting` and `:destination` still work. `publish: [:github]` releases only to GitHub, for a gem that is not on RubyGems:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  publish: [:github]
).install_tasks
```

The release still commits, tags, and pushes, and attaches the gem to the GitHub Release. It does not authenticate with RubyGems or push there, so it needs no trusted publisher, and no `id-token` permission without [attestations](../actions/release.md#build-provenance). [Containers](../containers.md) follow the GitHub Release, so `containers:` requires `:github` in `publish:`. [Preflight](../tasks.md#workflow-credentials) skips the Trusted Publishing check. `publish:` does not apply to [prerelease channels](#prerelease-channels), which list their own. [`Workflow::SemanticRubyGem`](semantic_ruby_gem.md) accepts the same keyword. `Workflow::ReviewedRubyGem` always publishes to RubyGems.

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
