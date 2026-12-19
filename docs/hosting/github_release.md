# `RubyGemRelease::Hosting::GitHubRelease`

Creates a GitHub Release with the `gh` command, after the gem is published and the commit and tag are pushed.

```ruby
require 'ruby-gem-release/hosting/github_release'

github = RubyGemRelease::Hosting::GitHubRelease.new
github.publish!(release, package: package)
```

## Repository

`repository:` is the target as `'OWNER/REPO'`. It defaults to `GITHUB_REPOSITORY`; outside Actions, `gh` uses the current checkout.

## Publish

`latest:` sets whether the release is marked latest when created or updated: `true`, `false`, or `nil` (default) to let GitHub decide and leave existing releases alone. Use `latest: false` on maintenance branches so an older release is never promoted, even briefly; the standard workflow does this by default on a [listed branch](../workflow/ruby_gem.md#branches). Existing releases are compared with GitHub's current latest first.

A [prerelease](../workflow/ruby_gem.md#prereleases) version, such as `1.2.0.rc1`, creates a release marked as a prerelease and not latest, whatever `latest:` says. A rerun corrects an existing release whose prerelease flag differs. A [prerelease channel](../workflow/ruby_gem.md#prerelease-channels) version, such as `0.2.0.pre.next.14`, is a prerelease too. When `INPUT_VERSION` names the channel, its tag and title keep Semantic Versioning syntax, `v0.2.0-next.14`.

`publish!(release, package: nil, artifacts: [], assets: nil)` creates a release with tag and title `vVERSION` from the [Release](../release.md) version. The tag must already exist on GitHub; it is never created here. With `release.notes`, the nonempty notes are passed in a private temporary `--notes-file` that is then deleted; otherwise GitHub generates notes. The standard workflow passes the released changelog section when it can read it. It returns the release URL printed by `gh`.

## Package

Reruns are safe. For an existing release, `publish!` checks metadata and assets, updates a differing title, latest status, or explicit notes, and uploads missing or changed assets with `--clobber`. Matching output is left alone, and generated notes are kept when none were passed. Assets without a server digest are downloaded and hashed. Invalid responses and duplicate asset names raise.

`package:` attaches the exact archives from [`Package::RubyGem#artifact`](../package/ruby_gem.md#artifact), with their filenames and checked digests, without rebuilding.

## Release Assets

`assets:` takes a configured [`Assets`](../assets.md) object, and attaches its verified retained files and inventory next to the package archives. Asset names must differ from the archive names. On an existing release, a hosted asset with the same SHA-256 is reused and a missing one is uploaded without `--clobber`. A hosted asset with the same name and different content raises instead of being replaced, unlike the gem archives above. The workflows pass `assets:` only when assets are configured.

## Removing Old Prereleases

`prune_prereleases!(channel:, keep:, current:)` deletes the GitHub prereleases of a [prerelease channel](../workflow/ruby_gem.md#keeping-channel-builds), and their tags, beyond the newest `keep`. It ranks builds by version, then by number. It never deletes the `current` tag or the highest build of a version that has no stable release. It only deletes releases marked as prereleases, including drafts, whose tags match the channel exactly, and channel tags without a release. It deletes the release first, then the tag, which is the order [immutable releases](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases) need. A release or tag that is already gone is skipped, and any other failure, such as a tag ruleset, raises. It returns the tags whose release or tag it deleted. `Workflow::RubyGem` calls it after publishing a build of a channel with `keep:`.

## Artifacts

Without `package:`, `artifacts:` takes existing file paths and defaults to none. Spaces are fine; line breaks and `#` raise, because `gh` reads `#` as an asset label.

## Authentication and Errors

Install `gh` and log in with `GH_TOKEN` or existing credentials. The workflow passes the Actions token, which needs `contents: write`.

Failed commands raise without retries. A rerun checks what exists and fixes missing or changed details and assets; see [Verify and Recover](../../RELEASING.md#verify-and-recover).

## Workflow Command

The `publish` workflow input defaults to `bundle exec rake release:publish`; call this class from it after `git.push!`. To skip GitHub Releases, set `hosting: nil` in [`Workflow::RubyGem`](../workflow/ruby_gem.md) or remove only `github.publish!` from manual callbacks. Removing the whole callback also stops gem publishing.
