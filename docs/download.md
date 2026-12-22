# Download Files Built Elsewhere

A release can include files it doesn't build: platform gems or binaries that other jobs built on other runners, assets of an earlier release, or a pinned file from the web. List them in `download:` on [`Workflow::RubyGem`](workflow/ruby_gem.md), [`Workflow::SemanticRubyGem`](workflow/semantic_ruby_gem.md), or [`Workflow::ReviewedRubyGem`](workflow/reviewed_ruby_gem.md). Each entry is a subclass of `RubyGemRelease::Download` for one kind of source, with an `into:` directory:

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/downloads'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  download: [
    # Every artifact of this workflow run whose name matches, each ZIP extracted.
    RubyGemRelease::Download::Artifact.new(name: 'binary-*', into: 'pkg/binaries'),
    # Every asset of this repository's published release v1.2.0 whose name matches.
    RubyGemRelease::Download::ReleaseAsset.new(tag: 'v1.2.0', name: 'example-1.2.0-*.tar.gz', into: 'pkg/previous'),
    # One file, which must have this SHA-256.
    RubyGemRelease::Download::URL.new(url: 'https://example.com/data/table-2.1.txt', sha256: '<64 hexadecimal digits>', into: 'pkg/data')
  ]
).install_tasks
```

| Class                                      | Downloads                                                                                                                                                                                                                                                                                                                               |
| ---                                        | ---                                                                                                                                                                                                                                                                                                                                     |
| `Download::Artifact` `name:`               | Every artifact of the current GitHub Actions run whose name matches `name:`, a name or a glob. Each ZIP is extracted into `into:`. The workflow's own `release-gem-*` recovery artifacts and `dry-run-release-gem-*` artifacts never match. The run must have at least one match, none expired or empty, and no two with the same name. |
| `Download::ReleaseAsset` `tag:`, `name:`   | Every uploaded asset of this repository's published, non-draft release `tag:` whose name matches `name:`, a name or a glob. There must be at least one match.                                                                                                                                                                           |
| `Download::URL` `url:`, `sha256:`, `name:` | One HTTPS file, saved as `name:`, which defaults to the last segment of the URL path. The download fails unless its SHA-256 equals `sha256:`.                                                                                                                                                                                           |

A name without `*`, `?`, `[`, or `{` matches exactly; otherwise it is a glob, with `{a,b}` alternatives.

## Order

Downloads run in the `download_files` [lifecycle stage](workflow/hooks.md): after the release commit, or after the source checks of a reviewed release, and before the gem build, the [asset](assets.md) package command, and the tag. So downloaded files can go into the gem or be attached as release assets. With `download:`, the assets `package_command:` is optional: without one, `files:` selects the downloaded files as they are. With one, it runs after the downloads, so it can repackage them or add files it builds. `artifact_check_command:` still checks every retained asset.

## Directories

Before downloading anything, every `into:` must be a repository-relative directory outside `.git` that Git ignores, such as one under `pkg/`, and must be empty or absent. It must not pass through a file or a symbolic link. Files land under it unchanged. Two downloads that produce the same path fail rather than replace each other. A ZIP entry that leaves its directory, or that isn't a regular file or directory, such as a symbolic link, fails. Each download and each extracted artifact is limited to 1,024 megabytes, and all downloads together to 4,096 megabytes.

A failed download can leave files behind; remove the directory before retrying in the same checkout.

## Credentials

Artifact and release downloads use the token that `gh` would: `GH_TOKEN`, then `GITHUB_TOKEN`, then `gh auth token`. Both interfaces set `GH_TOKEN` for the checkpoint and publication. They check the size GitHub reports and its SHA-256 digest when GitHub provides one. The token goes only to the GitHub API. Redirects to signed storage, and `Download::URL` downloads, never receive a credential, and every redirect must stay on HTTPS, at most five times.

Artifact downloads work only inside GitHub Actions, with `GITHUB_RUN_ID` and `GITHUB_REPOSITORY`, and need `actions: read`, which every release already needs to [verify its recovery artifact](actions/release.md#recovery-artifacts). The check runs only when an artifact entry actually downloads.

## Retries

The checkpoint downloads and records each file's path and SHA-256 in `release-downloads.json` in the release data directory. Publication, in the same attempt, reuses the files instead of downloading again, after checking that they are unchanged and that the record belongs to the same commit and attempt. A new attempt runs on a new runner and downloads again. See [Verify and Recover](../RELEASING.md#verify-and-recover) for what that means for reruns.

## Files from Other Jobs

Build each file in a job that the release job `needs`, and upload it with `actions/upload-artifact`:

```yaml
permissions:
  actions: read
  contents: write
  id-token: write

jobs:
  binaries:
    runs-on: ${{ matrix.entry.os }}
    permissions:
      contents: read
    strategy:
      matrix:
        entry:
          - { os: windows-latest, name: windows }
          - { os: macos-latest, name: macos }
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: ruby/setup-ruby@7eaac3fe3108dfb746bef3a3c1a21344d57923c7 # v1.348.0
        with:
          ruby-version: '3.3'
          bundler-cache: true
      - run: bundle exec rake binary
      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: binary-${{ matrix.entry.name }}
          path: pkg/binary/*
          if-no-files-found: error
          overwrite: true
  release:
    needs: binaries
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.11.0
    with:
      ruby-version: '3.3'
```

Give the files of different artifacts different names, since two files at the same path fail the release. Upload with `overwrite: true`: re-running all jobs then replaces each artifact, instead of failing the upload because an artifact with that name already exists. Artifacts don't keep executable permissions, so a package command that repackages downloaded binaries sets them again.

The earlier jobs build the dispatched commit, before the release commit, so don't let their files depend on what preparation edits, such as the changelog or an explicit `version` input. The release checks the downloaded bytes, but can't prove which source an earlier job built them from.

## Files in the Gem

Downloaded files are ignored by Git, so a gemspec that lists `git ls-files` leaves them out. Add them explicitly:

```ruby
spec.files = `git ls-files -z`.split("\x0") + Dir['pkg/data/*']
```

A [content audit](package/ruby_gem.md#content-audit) compares packed files with Git, so list downloaded files in both `expected_files:` and `generated:`.

## Prebuilt Platform Gems

Downloads can replace a `prepare-artifacts` command that runs `gh run download`. Download the platform gems that earlier jobs of the same run built, and publish them with [`Package::Prebuilt`](package/collection.md) and its reviewed digests in a `Package::Collection`. A prebuilt archive needs to exist only once it is used, after the download. List the downloaded gems in the `artifacts` input to keep them in the recovery artifact:

```ruby
provider = RubyGemRelease::ExecutionProvider.current
RubyGemRelease::Workflow::ReviewedRubyGem.new(
  branches: ['main'],
  download: [RubyGemRelease::Download::Artifact.new(name: 'gems-java', into: 'pkg/java')],
  package: RubyGemRelease::Package::Collection.new(
    packages: [
      RubyGemRelease::Package::RubyGem.new(directory: File.join(provider.directory, 'ruby')),
      RubyGemRelease::Package::Prebuilt.new(path: 'pkg/java/example-1.2.3-java.gem', sha256: reviewed_java_digest,
                                            name: 'example', version: '1.2.3', platform: 'java')
    ]
  ),
  provider: provider
).install_tasks
```

## Testing

Pass a `RubyGemRelease::Downloads` with a [`RubyGemRelease::RSpec::DownloadSource`](testing.md#local-downloads) as `download:` to test a release without network requests. `Downloads.new(entries, fetcher:)` takes any object that implements `artifacts`, `release_assets(tag)`, and `url(location)`; the first two take a block that selects names.
