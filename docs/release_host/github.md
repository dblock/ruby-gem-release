# `RubyGemRelease::ReleaseHost::GitHub`

Creates a GitHub Release with `gh`, after the gem is published and the commit and tag are pushed. The standard workflow uses it by default.

```ruby
require 'ruby-gem-release/release_host/github'

github = RubyGemRelease::ReleaseHost::GitHub.new
github.publish!(release, package: package)
```

In manual callbacks, call it from your `publish` callback after `git.push!`. To skip GitHub Releases, pass `host: nil` to [`Workflow::RubyGem`](../workflow/ruby_gem.md), or remove `github.publish!` from your callback. Common rules are in [GitHub Releases](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#github-releases).

Install `gh` and log in with `GH_TOKEN` or existing credentials. The token needs `contents: write`.

## Options

- `repository:` is `'OWNER/REPO'`. It defaults to `GITHUB_REPOSITORY`; outside Actions, `gh` uses the checkout.
- `latest:` is `true`, `false`, `:highest`, or `nil` (default), which lets GitHub decide and leaves existing releases alone. `:highest` keeps a new release from replacing a latest release with a higher version. The standard workflow uses it for [tag-only releases](../workflow/ruby_gem.md#tag-only-releases) and [releases through a pull request](../workflow/ruby_gem.md#releases-through-pull-requests). Use `latest: false` on maintenance branches; the standard workflow does this on a [listed branch](../workflow/ruby_gem.md#branches).

A [prerelease](../workflow/ruby_gem.md#prereleases) or [channel](../workflow/ruby_gem.md#prerelease-channels) version is marked as a prerelease and not latest, whatever `latest:` says. When `INPUT_VERSION` names the channel, the tag and title use `v0.2.0-next.14`.

## Publish

`publish!(release, package: nil, artifacts: [], assets: nil)` creates the release `vVERSION` and returns its URL. The tag must already exist on GitHub. With `release.notes`, those nonempty notes are used; otherwise GitHub generates them.

- `package:` attaches the exact archives of a [package](../packages.md), without rebuilding.
- `assets:` attaches the verified files and inventory of an [`Assets`](../assets.md) object. Asset names must differ from the archive names.
- `artifacts:`, without `package:`, takes existing file paths. Line breaks and `#` raise, because `gh` reads `#` as an asset label.

## Reruns

An existing release is checked and fixed: a differing title and wrong latest or prerelease flags are updated, and missing assets are uploaded. A gem archive with different content is replaced (`--clobber`). A release asset from `assets:` with the same name and different content raises instead. The notes are written only when the release is created, so a rerun keeps notes that a person edited. Invalid responses and duplicate asset names raise.

Failed commands raise without retries. See [Verify and Recover](../../RELEASING.md#verify-and-recover).

## Removing Old Prereleases

`prune_prereleases!(channel:, keep:, current:)` deletes a channel's GitHub prereleases and their tags beyond the newest `keep`, by version then number. The workflow calls it for a channel with [`keep:`](../workflow/ruby_gem.md#keeping-channel-builds).

- It deletes only published prereleases whose tags match the channel exactly, and channel tags left without a release. Drafts stay.
- It never deletes the `current` tag or the highest build of a version without a stable release.
- It deletes the release before the tag, as [immutable releases](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases) require.
- Releases and tags already gone are skipped. Other failures raise.

It returns the deleted tags.
