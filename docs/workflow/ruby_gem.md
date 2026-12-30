# `RubyGemRelease::Workflow::RubyGem`

The standard workflow releases the version in your repository. Start with [Usage](../../README.md#usage). `version:` and `changelog:` are required. Everything else is optional.

## Version

`version:` is a [version object](../usage.md#version-objects) with `read`, `set!(value)`, and `increment!(from:)`.

A new version must be higher than every release tagged on the current branch's history, so a [listed branch](#branches) can still release an older line. A rerun of the same release is allowed. A new [channel](#prerelease-channels) build compares the stable version it previews with the stable releases on the branch's latest commit, so prereleases do not block it.

## Next Version

`next_version:` picks the part to increment after a release: `:patch` (default), `:minor`, or `:major`, as a Symbol or String. For example, `:minor` starts `1.3.0` after `1.2.1`. A custom version object needs `increment!(from:, part:)` for `:minor` and `:major`.

`next_version: nil` changes nothing after the release. Before the next release:

- set the new version yourself, or enter it as the `version` input;
- add a new `Next` or `Unreleased` section to a handwritten changelog;
- raise the version file, if you use [channels](#prerelease-channels), which read it;
- use `release_references:` instead of [`Version::References`](../versions.md), which updates files only during the bump.

## Releases Through Pull Requests

By default, a release pushes its commits to the branch. With `branch_updates: :pull_request`, it pushes only the tag, and then opens a pull request that brings the commits to the branch. Use this when the branch takes changes only through pull requests. The [design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#releases-through-tags-and-pull-requests) has every rule.

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  branch_updates: :pull_request
).install_tasks
```

On GitHub, first [allow the job to open the pull request](../actions/release.md#release-through-a-pull-request).

- The pull request `Release X.Y.Z` comes from the branch `release/vX.Y.Z`. It has the release commit and the commit of the next development version. A branch named `release` blocks these names.
- It opens after the gem is published and verified, and before the success callbacks. When neither commit exists, there is no pull request.
- Merge it before the next release, with any merge method. Until then, a new release stops and names the pull request. A [channel](#prerelease-channels) build stops while it is open.
- If the pull request was closed, or its branch is gone, merge the tag into the branch instead.
- The branch can move during the release. If its changelog changed after the source commit, the log and the pull request warn you, because a new entry can merge into the released section.
- [Preflight](../actions/release.md#release-prerequisites) and [`release:trust:add`](../trusted_publishing.md#branch-rules) say when your branch rules need this setting, but never change it. It does not help with rules that refuse the pull request too, such as signed commits. A [tag-only release](#tag-only-releases) does.
- Fix conflicts in the pull request. Never move the tag.
- The release commit has a `Branch-Updates: pull-request` trailer. It tells later releases that this version belongs to the branch.
- Cut a [maintenance branch](#branches) from the tag of its release, or from `master` after the merge and before the next release. A merge into another branch counts when your branch has the merge commit. So you can also rename the default branch.
- Start the next release from the merge or a later commit. An older commit still has the changelog entries of the last release, so its release stops when the host names the merge commit, as GitHub does.

If the pull request cannot be opened, the release fails after publication and says why. Run it again from the same commit to open it. An existing pull request from that branch, in any state, is left alone.

The `host:` object finds and opens pull requests. A custom one implements `pull_requests(branch)`, which returns `RubyGemRelease::PullRequest` objects, newest first. The `merge_commit` of a merged one is optional, and says which commit merged it. The host also implements `open_pull_request!(branch:, base:, title:, body:)`, which returns one. A custom `git:` object must have the same `branch_updates`.

## Tag-Only Releases

With `branch_updates: :none`, a release pushes only the tag, and the branch stays as it is. Use this when branch rules refuse the push, or when you prefer to edit the version and the changelog yourself. The [design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#tag-only-releases) has every rule.

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  branch_updates: :none
).install_tasks
```

Before you release `1.2.3`, merge a changelog section for it that has its date. Then dispatch the release with the version, such as `gh workflow run release.yml -f version=1.2.3`.

- The `version` input is required, except for [channels](#prerelease-channels) and [semantic releases](semantic_ruby_gem.md#tag-only-releases). The version file can stay at any lower version, or at a placeholder such as `0.0.0`.
- A [channel](#channel-version-and-tag) builds on the next patch after the highest stable release of the branch when the version file has no higher version.
- A release without a dated changelog section for the version stops before any edit. With `changelog: nil` or [generated notes](../changelogs.md#github-release-notes), no section is needed.
- The version and reference edits go into a release commit that only the tag points at. When nothing changes, the tag is on the source commit. To always tag it, see [Tag the Source Commit](#tag-the-source-commit).
- `next_version:` must stay unset or `nil`.
- The branch can move during the release. Several versions can be released from the same commit.
- The release commit has a `Branch-Updates: none` trailer. It tells later releases that this version belongs to the branch.
- A release takes GitHub's "latest" label only when its version is higher than the current latest release.

To finish a failed release, run it again from the same commit with the same version. When the branch has moved, give that commit as the [`commit` input](../actions/release.md#release-an-earlier-commit). A custom `git:` object must have the same `branch_updates`.

### Tag the Source Commit

A tag-only release still makes a commit when it edits a file. Add `tag_updates: :none` to edit nothing and tag the source commit itself. The [design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#a-tag-on-the-source-commit) has every rule.

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  branch_updates: :none,
  tag_updates: :none
).install_tasks
```

The version file keeps its own version, such as the placeholder `0.0.0`. The gemspec gets the released version in `RGR_RELEASE_VERSION` while the gem is built, so read it there:

```ruby
spec.version = ENV.fetch('RGR_RELEASE_VERSION', Example::VERSION)
```

- The gem must have the released version. Otherwise the release stops before it tags, pushes, or publishes anything. This also holds for [GitHub-only releases](#github-only-releases) and [channels](#prerelease-channels). A gemspec that reads only the version file works when that file already has the version.
- `Example::VERSION` in the gem is still the version of the file. Code that must know the released version can read it from `Gem.loaded_specs`.
- A build from the tag without the variable has the version of the file.
- The gem, the [SBOM](../assets.md#sbom), the [assets](../assets.md), and the GitHub Release have the released version. In callbacks and hooks it is `ctx.release.version`, so `validate:` can pass it to a command. The `test` step gets it as `RELEASE_VERSION`.
- The release stops before it builds if a reference, the `prepare-command`, or a hook changes a tracked file, or adds one that Git does not ignore. If the job writes `Gemfile.lock`, commit it or ignore it.
- `branch_updates:` must be `:none`. A [semantic release](semantic_ruby_gem.md#tag-only-releases) also needs `changelog: nil`.
- After a change of `tag_updates:`, a [channel](#prerelease-channels) makes a new build of the same commit.

A custom `git:` object must have the same `tag_updates`.

## References

Update other files that name the version. Each option maps file paths or `Dir.glob` patterns to regular expressions with a `version` capture:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  version_references: { 'package.json' => [/"version": "(?<version>[^"]+)"/] },
  release_references: { 'README.md' => [/gem 'example', '~> (?<version>[^']+)'/] }
).install_tasks
```

- `version_references` hold the version of the package itself. A release sets them to the release version, and the bump to the next version.
- `release_references` point at the latest stable release, such as an installation snippet. They change in the release commit only.

Every pattern must match its file, or at least one file of its glob, and a missing file fails. All files are checked before any is written. See [`Version::ReferenceSet`](../versions.md).

A match in a file in `.github/workflows` stops the release before publication, because the token of a workflow cannot push a change to it. It stops whatever token you use, even one that may change workflow files. This includes a file that has the released version already, because the next development version would change it. A [tag-only release](#tag-only-releases) accepts a file that has the released version already.

## Branches

Releases run from the default branch. To release patches from a maintenance branch, list the branches by exact name:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  branches: ['master', '1-2-stable']
).install_tasks
```

The list replaces the default, so include the default branch. A release from a listed branch:

- pushes the release commit, tag, and next version to that branch, and leaves the default branch alone;
- needs the checkout at the branch tip, and stops if the branch moves;
- creates the GitHub Release with `latest: false`, unless you pass your own `host:`.

To set up the branch:

1. Start it from the `Prepare next development iteration` commit that follows the release tag. Otherwise pass the `version` input.
2. Keep the release workflow file and this Rakefile on it.
3. Allow it in the `release` environment, and in [any other](../actions/release.md#require-approval-for-a-release) that you release in, if they limit deployment branches.
4. Dispatch from it, for example with `gh workflow run release.yml --ref 1-2-stable`.

Semantic releases do not support `branches:`.

## Prereleases

A version with a prerelease suffix, such as `1.2.0.rc1` or `1.2.0.beta.2`, releases a prerelease. Set it in the version file or pass it as the `version` input. Use RubyGems syntax: each dot-separated segment of the suffix starts with a letter and contains only letters and digits, or, after the first, is a number without leading zeros. `1.2.0-rc.1` fails.

- `gem install` and version requirements skip it unless asked with `--pre` or the exact version.
- The GitHub Release is marked as a prerelease and never as latest, whatever `latest:` says.
- The changelog gets a heading for it, such as `## 1.2.0.rc1 (2026/12/19)`.
- `release_references` stay at the latest stable release. `version_references` follow the prerelease.
- Unless `next_version: nil`, the built-in version objects move to the next prerelease, such as `1.2.0.rc2`, whichever part `next_version:` names. A custom `increment!` receives the prerelease as `from:` and decides.

To finish, set the version to `1.2.0`, for example with the `version` input. [GitHub generated notes](../changelogs.md) start at the last stable tag, so the final notes cover every prerelease.

## Prerelease Channels

A [channel](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#prerelease-channels) releases a prerelease from each passing build:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  channels: { next: RubyGemRelease::Channel.new }
).install_tasks
```

The `version` input selects the release: empty releases the version file, `1.2.0` releases that version, and `next` builds the `next` channel. The [exact version](#exact-build-version) of a build, such as `1.2.0.pre.next.3`, makes that build. `Channel.new` takes:

| Argument        | Default     | Meaning                                                                                               |
| ---             | ---         | ---                                                                                                   |
| `destinations:` | `[:github]` | Where builds go: `:github` (the GitHub Release) and `:rubygems`. With `host: nil`, use `[:rubygems]`. |
| `keep:`         | All         | How many GitHub Releases of the channel to [keep](#keeping-channel-builds).                           |

Channel names use lowercase letters, digits, and hyphens, and start with a letter. No part between hyphens may be empty or a number with leading zeros. `major`, `minor`, and `patch` are reserved. An undeclared name fails and lists the declared channels.

### Channel Version and Tag

The build is `<version>-<channel>.<n>`, where `<version>` is the one in the version file. It must be stable and not released yet. In a [tag-only workflow](#tag-only-releases), the version file is used only when it is higher than the highest stable release of the branch, or when there is no such release. Otherwise the build uses the next patch after that release. If another branch released that patch, raise the version file. `n` is one more than the highest tag of that channel and version, starting at 1. Tags use Semantic Versioning, and the gem uses RubyGems syntax:

| Git Tag and GitHub Release | Gem Version            |
| ---                        | ---                    |
| `v0.2.0-next.14`           | `0.2.0.pre.next.14`    |
| `v0.2.0-next-gen.3`        | `0.2.0.pre.next.gen.3` |

The real `0.2.0` sorts above every channel build. During a run, `INPUT_VERSION` is the channel name or the exact version, and `RELEASE_CHANNEL_VERSION` and `RELEASE_VERSION` hold the gem version. A custom `prepare-command` should use `RELEASE_CHANNEL_VERSION`.

### Exact Build Version

An earlier job may choose the version of a build and pass it on, in the RubyGems form, such as `1.2.0.pre.next.3`. It is a build of the `next` channel, with the destinations and settings of that channel.

- It must be the next build of the channel, or the build that the commit already has. Any other build version fails, and the error names the right one.
- In a [tag-only workflow](#tag-only-releases), a version that was the next build before a newer stable release of the same branch is still accepted. It fails for a commit that lacks the code of a lower release.
- Pass that version to the later jobs, and not `next`. A stable release between two jobs changes the version that `next` selects.
- A prerelease of no declared channel, such as `1.2.0.rc1` or `1.2.0.pre.beta.1`, is an ordinary [prerelease](#prereleases), and cannot start from `workflow_run`.

### What a Channel Release Does

It runs the same steps as a release, except:

- Only the version file and `version_references` change, not the changelog or `release_references`. No pending notes are needed.
- The change is committed outside any branch, and only the tag is pushed. Nothing is committed back. With [`tag_updates: :none`](#tag-the-source-commit), there is no commit, and the tag is on the tested commit.
- The tag is pushed before the gem is published, because it reserves the number. If publication then fails, the tag stays and a rerun finishes the build.
- The branch may move on during the run, as long as it still holds the built commit. It follows `branches:`, so it can build a maintenance branch.
- A rerun reuses the tag of the commit, even after a newer stable release, and [reconciles that prerelease](../../RELEASING.md#verify-and-recover). A new build fails for a commit that another build already includes, or that lacks the commit that the highest stable release of the branch was made from. A commit of a side branch can lack it, even after the merge.
- If another run pushed the tag first, the run fails: start a new one. If the stable version was released while a new build runs, nothing is published. In a tag-only workflow, the build continues with the version it has.
- Notes come from a changelog that generates them, such as [`GitHubReleaseNotes`](../changelogs.md). Otherwise they list up to 250 commit subjects since the last stable tag. With `changelog: nil`, they are the single line `Release X.Y.Z.`.
- The GitHub Release is a prerelease, never latest, with the same gem, [assets](../assets.md), [downloads](../download.md), and [attestation](../actions/release.md#build-provenance) as a release.

### Publishing Channel Gems

`Channel.new(destinations: %i[github rubygems])` also pushes each build to RubyGems, with [trusted publishing](../trusted_publishing.md). `destinations: [:rubygems]` skips the GitHub Release. RubyGems versions are permanent: yanking only hides them, and `keep:` does not remove them. Every passing commit adds one.

### Using Prerelease Builds

From RubyGems, `gem install example --pre` installs the newest prerelease. In a Gemfile:

```ruby
gem 'example', '>= 0.2.0.pre.next' # or '0.2.0.pre.next.14' for one build
```

From GitHub only, download the newest build of the channel, since `releases/latest` skips prereleases:

```sh
tag=$(gh release list --repo owner/example --json tagName --jq '[.[].tagName | select(test("-next\\.[0-9]+$"))][0]')
gh release download "$tag" --repo owner/example --pattern '*.gem'
gem install ./example-*.gem
```

### Keeping Channel Builds

All builds are kept by default. A failed publication leaves a channel tag without a GitHub Release, and `keep:` counts it as a build. `keep: 10` keeps the newest 10 GitHub Releases of the channel, ranked by version, then number:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  channels: { next: RubyGemRelease::Channel.new(keep: 10) }
).install_tasks
```

- Older releases are deleted with their tags after each build. Drafts stay.
- The current build is always kept. So is the highest build of each unreleased version, which numbers the next one. So more than 10 may remain.
- Real releases, manual prereleases, other channels, and RubyGems versions are never touched.
- A tag left without a release is deleted on the next run.
- If cleanup fails, the build stays published and the run fails. Rerun it to finish.
- `keep:` needs `:github` in `destinations:`, `contents: write`, and tag rulesets that allow deleting channel tags. It works with [immutable releases](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases), where a deleted tag name can never be reused.

### Channel Caller Workflow

Add `.github/workflows/next.yml` to build the channel after your `Test` workflow passes:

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
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.12.0
    with:
      ruby-version: '3.4'
      version: next
```

- The run builds the commit that was tested, from the branch `Test` ran on. To also build from a maintenance branch, list it under the trigger's `branches:` and in the workflow's `branches:`. A `workflow_run` channel run fails unless it was a push to this repository, so fork and pull request code never gets release credentials.
- `contents: write` pushes tags and releases, and `actions: read` verifies the [recovery artifact](../actions/release.md#recovery-artifacts). Add `id-token: write` to publish to RubyGems, and both `id-token: write` and `attestations: write` to attest.
- With `workflow_run`, only a build of a declared channel is accepted. Any other release fails before it changes anything, also in a dry run: an empty version, a stable version, and a prerelease of no declared channel, such as `1.2.0.rc1` or `1.2.0.pre.beta.1`. An earlier job that passes on an empty output therefore releases nothing. Start other releases with `workflow_dispatch`, `push`, or `schedule`.
- The reusable workflow runs one build at a time in each queue, and keeps only the newest waiting one, even when that one builds another branch. Builds of different queues can run at the same time:
  - A build by name, such as `next`, waits in the queue of its channel.
  - An [exact version](#exact-build-version) after CI waits in one queue for all channels, so a build of another channel can replace it.
  - An exact version started in any other way, such as by hand, waits with the releases.
- Builds run in the `release` environment. Allow the default branch there. Required reviewers would have to approve every build. To hold only releases, [use another environment](../actions/release.md#require-approval-for-a-release) for them.

### Workflows with Channels

Only `Workflow::RubyGem` has channels, with either the reusable workflow or the composite action. The [reviewed](reviewed_ruby_gem.md) and [semantic](semantic_ruby_gem.md) workflows reject them.

## Floating Tags

[Floating tags](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#floating-tags), such as `v1` and `v1.2`, point at the latest stable release of a line. They are off by default:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: version,
  changelog: changelog,
  floating_tags: %i[major minor]
).install_tasks
```

`%i[major minor]` moves both tags, and `%i[major]` moves only `v1`. They move after the GitHub Release is published.

- A tag never moves back. Releasing `1.0.4` after `1.1.0` moves `v1.0` and leaves `v1`.
- Prereleases and channel builds move no tags.
- A rerun moves the tags that are left. A tag changed by someone else during the run stops it.
- A tag at a commit with no release tag of its line is never moved. Inspect it first.
- Tag rulesets must allow creating and updating these tags, or [preflight](../tasks.md#workflow-credentials) fails. A semantic release checks only the tags of the current version.
- Removing `:minor` later leaves the `vX.Y` tags where they are.

A custom `git:` object must implement `floating_tags!(version, kinds)`.

## Changelog

`changelog:` is [`KeepAChangelog` or `Intridea`](../changelogs.md), or your own object with `release!(release)` and `next!(release)`. Set `changelog: nil` to skip it.

Validation passes when there are pending notes (`pending?`) or a section for this version (`released?(version)`), so reruns work. A custom changelog implements both, or you pass `validate: ->(ctx) { ... }`, which raises or returns `false` to fail.

An object with `generate_notes(release, source_commit:)`, such as [`GitHubReleaseNotes`](../changelogs.md), supplies the notes instead of editing a file. It is called once, and reruns reuse the saved notes.

The GitHub Release uses the release's own notes, or else `changelog.notes(version)`. A missing or empty section fails before anything is published. With `changelog: nil`, the notes are the single line `Release X.Y.Z.`, on channel builds too. With a changelog without `notes`, GitHub generates them. For GitHub's notes without a changelog file, pass [`GitHubReleaseNotes`](../changelogs.md#github-release-notes).

## Package

`package:` defaults to [`Package::RubyGem`](../packages.md). A custom one implements `version`, `build!(release)`, `artifact(release)`, and `built?(release)`. `gemspec` is optional.

## Publisher

`publisher:` defaults to [`Publisher::RubyGems`](../publisher.md). A custom one implements `authenticate!(provider:)`, `published?(release, package:)`, `publish!(release, package:)`, and `authentication`. Subclass [`Publisher`](../publisher.md) to keep existing credentials. It must publish the exact built archive and raise on failure, so that nothing is pushed.

## Git

`git:` defaults to [`SourceControl::Git`](../source_control/git.md) on the checked-out branch. A custom one implements `stage_changes!`, `commit!`, `tag!`, `push!`, and `commit_next!`. To [restore edited files](../actions/release.md#failed-releases) after a failure, it also implements `stage_release!` and `restore_release!`. With generated notes, `tag!` also takes `notes:`, and `tag_commit(version)` and `release_notes(version)` let reruns read the notes from the tag.

## Execution Provider

`provider:` defaults to [`ExecutionProvider.current`](../execution.md). It supplies inputs, passes values between steps, and provides temporary storage and platform authentication. No GitLab provider is included.

## Release Host

`host:` defaults to [`ReleaseHost::GitHub`](../release_host/github.md). A custom one implements `publish!(release, package:)`, safe to repeat, and `prune_prereleases!(channel:, keep:, current:)` for channels with `keep:`. `host: nil` still publishes the gem and pushes to Git.

## GitHub-Only Releases

For a gem that is not on RubyGems, publish only to GitHub:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  destinations: [:github]
).install_tasks
```

`destinations:` takes `:github` and `:rubygems`, and defaults to both. A GitHub-only release:

- commits, tags, pushes, and attaches the gem to the GitHub Release;
- does not log in to RubyGems, so it needs no trusted publisher, and `id-token: write` only for [attestations](../actions/release.md#build-provenance).

[Containers](../containers.md) require `:github`. Channels list their own `destinations:`. The reviewed workflow always publishes to RubyGems.

## Assets

`assets:` takes a [`RubyGemRelease::Assets`](../assets.md) object, or your own with `build!(release, name:, reserved:)`, `artifacts(release)`, and `package_command`. The command runs on the release commit, after the gem and before the tag. It is required unless `download:` is set. When an SBOM is configured, `build!` also gets `sbom:`, as [SBOM](../assets.md#sbom) describes.

## SBOM

`sbom:` takes `{ generate: :cyclonedx }` to [generate an SBOM](../assets.md#generated-sbom), with an optional `include:` list of [your own files](../assets.md#include-your-own-files), or the path of the [SBOM](../assets.md#sbom) that your build writes. It is attached to the GitHub Release and can be [attested](../actions/release.md#sbom-attestation). It requires `:github`.

## Download

`download:` takes an array of [download entries](../download.md), or a `RubyGemRelease::Downloads` with your own fetcher. Files arrive after the release commit and before the gem and assets are built.

## Install Tasks

`install_tasks` registers the release tasks. It runs nothing and changes no files. Do not combine it with `Tasks.install`. A release then follows the [release order](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#release-order) with the [execution steps](../actions/release.md#execution). Each process reloads the Rakefile.

`success:` and `failure:` lambdas send [notifications](../tasks.md#success-and-failure).

To use `attestations`, a custom workflow implements `attestation_subjects(release)`, which returns the path of every published file. If it publishes container images, it also implements `attestation_images(release)`, which returns a hash of `registry/repository` names to index digests in hexadecimal. To attest an SBOM, it implements `attestation_sbom(release)`, which returns the path of the retained SBOM, and passes `sbom:` to its [`Environment`](environment.md).

### Custom Attestation Checks

Only the `publish` of the built-in workflows checks the attestations. A custom workflow, or a [custom `tasks.publish` callback](../usage.md#custom-callbacks), must do it after the files are built and before it publishes anything:

```ruby
attestation = RubyGemRelease::Workflow::Attestation.new(provider: provider)
attestation.check_requested!
attestation.verify!(workflow.attestation_subjects(release), images: workflow.attestation_images(release))
```

`check_requested!` fails if a requested kind was not made. `verify!` fails if a file or image differs from what was attested, and does nothing when nothing was attested. Leave out `images:` if the workflow publishes none.

## Lifecycle Hooks

Add checks or file edits with [`before(stage)` and `after(stage)`](hooks.md).

## Errors

Any error stops the release. If you replace an object, keep the publication order and publish the exact built archive.
