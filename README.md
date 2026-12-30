<img src="assets/logo.png" alt="A faceted ruby gemstone with an upward release arrow" width="160">

# Ruby Gem Release

[![Gem Version](https://img.shields.io/gem/v/ruby-gem-release.svg)](https://rubygems.org/gems/ruby-gem-release) [![Test](https://github.com/dblock/ruby-gem-release/actions/workflows/test.yml/badge.svg)](https://github.com/dblock/ruby-gem-release/actions/workflows/test.yml) [![Lint](https://github.com/dblock/ruby-gem-release/actions/workflows/lint.yml/badge.svg)](https://github.com/dblock/ruby-gem-release/actions/workflows/lint.yml) [![Package](https://github.com/dblock/ruby-gem-release/actions/workflows/package.yml/badge.svg)](https://github.com/dblock/ruby-gem-release/actions/workflows/package.yml) [![Coverage Status](https://coveralls.io/repos/github/dblock/ruby-gem-release/badge.svg?branch=master)](https://coveralls.io/github/dblock/ruby-gem-release?branch=master)

**Release your Ruby gem from GitHub Actions without maintaining custom release scripts or storing a RubyGems API key.**

Implements [Releases as Code](https://code.dblock.org/2026/11/12/releases-as-code.html) for Ruby gems. You start a GitHub Actions workflow, and it:

- runs your tests,
- publishes the gem to RubyGems,
- updates the changelog (optional),
- creates a Git tag and a GitHub Release,
- moves [floating tags](docs/workflow/ruby_gem.md#floating-tags) such as `v1` (optional),
- bumps the version for the next development iteration.

See also [npm-package-release](https://github.com/dblock/npm-package-release), [rust-crate-release](https://github.com/dblock/rust-crate-release), [nuget-package-release](https://github.com/dblock/nuget-package-release), [swift-package-release](https://github.com/dblock/swift-package-release), and the [shared conventions and feature map](https://github.com/dblock/releases-as-code).

## Installation

Requires Ruby 3.3+, GitHub Actions, and RubyGems Trusted Publishing. Add the gem to your development dependencies, with `commonmarker` if you keep a Markdown changelog:

```ruby
group :development do
  gem 'commonmarker', '~> 2.10'
  gem 'ruby-gem-release'
end
```

## Usage

### 1. Configure Your Gem

Install the release tasks in your Rakefile, naming your version file and changelog format:

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/changelog'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new
).install_tasks
```

With these defaults, a release:

- uses the only gemspec in the repository root,
- fails if the changelog has no pending notes,
- moves the pending notes under a new release heading,
- publishes to RubyGems and GitHub Releases,
- bumps the patch version afterwards,
- dates the release in UTC.

See [Configuration](#configuration) to change them.

If your Rakefile also installs the Bundler gem tasks, disable the local Bundler `release` tasks so nobody can publish around the workflow. See [Bundler Release Tasks](docs/usage.md#bundler-release-tasks).

Every release starts by checking that the checkout is clean, and Ruby setup installs gems inside it. Add what it writes to `.gitignore`, leaving out the lockfile if you commit it:

```gitignore
/vendor/bundle/
/.bundle/
/Gemfile.lock
```

With a [release Gemfile](docs/actions/release.md#release-gemfile), ignore its lockfile instead, such as `/gemfiles/release.gemfile.lock`. A [dry run](docs/actions/release.md#dry-run) fails and lists any missing lines.

### 2. Add the Release Workflow

Save this as `.github/workflows/release.yml` and set your Ruby version:

```yaml
name: Release

on:
  workflow_dispatch:
    inputs:
      version:
        description: Optional release version overriding the checked-in version.
        type: string
        required: false
      rubygems-owner:
        description: RubyGems account ID for first publication; omit for an existing gem.
        type: string
        required: false

permissions:
  actions: read
  contents: write
  id-token: write

jobs:
  release:
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.12.0
    with:
      ruby-version: '3.3'
      version: ${{ inputs.version }}
      rubygems-owner: ${{ inputs.rubygems-owner }}
```

### 3. Enable Trusted Publishing

Trusted Publishing lets GitHub Actions publish to RubyGems without a stored API key.

1. In your GitHub repository, open **Settings → Environments** and create an environment named `release`. Or run `gh api --method PUT repos/{owner}/{repo}/environments/release` from your repository directory.
2. On RubyGems, open the [pending trusted publishers page](https://rubygems.org/profile/oidc/pending_trusted_publishers) for a new gem, or your gem's **Trusted publishers** page (for example `https://rubygems.org/gems/example/trusted_publishers`) for an existing gem.
3. Create a [trusted publisher](https://guides.rubygems.org/trusted-publishing/#using-reusable-workflows) with your gem's repository, workflow filename `release.yml`, and environment `release`.
4. Set the separate workflow repository fields to `dblock` and `ruby-gem-release`. This tells RubyGems to trust this project's reusable workflow.

For an existing gem, `bundle exec rake release:trust:add` does steps 2 to 4 through the RubyGems API. See [Trusted Publishing Setup](docs/trusted_publishing.md).

To check the setup without releasing, run a [dry run](docs/actions/release.md#dry-run).

Anyone with write access can now dispatch a release, without admin access or RubyGems credentials. The `release` environment alone restricts nothing. To require approval from a maintainer, configure [required reviewers and deployment branches](RELEASING.md#maintainer-approved-publication).

### 4. Make a Release

Your branch rules must allow the workflow to push release commits and tags ([branch permissions](RELEASING.md#one-time-setup)). If they do not, release [through a pull request](docs/workflow/ruby_gem.md#releases-through-pull-requests) or with [only a tag](docs/workflow/ruby_gem.md#tag-only-releases). Run your tests, review the changes, then dispatch from your default branch. Dispatching starts a real release. With required reviewers, it waits for approval.

Do not merge into the default branch while a release runs. If that happens, see [recovery](docs/actions/release.md#default-branch-advanced-during-publication).

**First release:** pass your numeric RubyGems account ID, shown on the Pending Trusted Publishers page, as `rubygems-owner`. This account will own the new gem:

```sh
gh workflow run release.yml -f rubygems-owner=YOUR_ACCOUNT_ID
```

**Later releases:** omit `rubygems-owner`. The trusted publisher is still required:

```sh
gh workflow run release.yml
```

To release a different version, enter it in the dispatch form or pass `-f version=1.2.3`. See [Release Version](docs/actions/release.md#release-version).

For a real-world example of adding this to an existing gem, see [ruby-link-checker #26](https://github.com/dblock/ruby-link-checker/pull/26).

## Configuration

The Rakefile keywords of the [standard workflow](docs/workflow/ruby_gem.md) configure a release. To keep the settings in `rgr.json` instead, use the [configuration file](docs/configuration.md). For example:

- `next_version: :minor` or `:major` [bumps another part](docs/workflow/ruby_gem.md#next-version).
- [`Changelog::GitHubReleaseNotes`](docs/changelogs.md#github-release-notes) publishes GitHub's generated notes from merged pull requests instead of keeping a changelog.

Workflow inputs, such as `timezone` and command overrides, are in the [Actions reference](docs/actions/release.md#inputs).

## Features

- [Trusted Publishing](docs/workflow/ruby_gems_credentials.md) publishes to RubyGems without a stored API key, and [`release:trust:add`](docs/trusted_publishing.md) sets it up for an existing gem. A [new gem](docs/trusted_publishing.md#new-gems) starts with a pending publisher.
- [Changelogs](docs/changelogs.md) in Keep a Changelog or Intridea format become the notes of the release, or [GitHub generates the notes](docs/changelogs.md#github-release-notes).
- [Dry Runs](docs/actions/release.md#dry-run) check, test, and build a release without publishing it. A tag-only release or a channel build can then [release the same commit](docs/actions/release.md#release-an-earlier-commit), from 0.13.0.
- [Release Approval](docs/actions/release.md#require-approval-for-a-release) waits for a reviewer. From 0.13.0, it can hold releases but not dry runs.
- [Recovery](RELEASING.md#verify-and-recover) finishes a failed release without publishing twice.
- [Several Gems per Release](docs/packages.md#several-gems) share one version.
- [Version and Release References](docs/workflow/ruby_gem.md#references) keep the version in other files current.
- [Markdown Section Editing](docs/markdown.md) updates one section of a file, such as the README, from a hook.
- [Next Development Version](docs/workflow/ruby_gem.md#next-version) picks the version part to increment after a release, or turns that off.
- [Floating Tags](docs/workflow/ruby_gem.md#floating-tags), such as `v1` and `v1.2`, follow the latest release.
- [Releases Through Pull Requests](docs/workflow/ruby_gem.md#releases-through-pull-requests), from 0.13.0, push only the tag, then open a pull request that brings the release to the branch.
- [Tag-Only Releases](docs/workflow/ruby_gem.md#tag-only-releases), from 0.13.0, push only the tag and leave the branch unchanged. They can also [tag the source commit](docs/workflow/ruby_gem.md#tag-the-source-commit) without any edit.
- [Semantic Releases](docs/workflow/semantic_ruby_gem.md) choose versions and write notes from commit messages.
- [Reviewed Releases](docs/workflow/reviewed_ruby_gem.md) publish a signed tag that already exists.
- [Maintenance Branches](docs/workflow/ruby_gem.md#branches) release from the branches that you list, not only the default one.
- [Prerelease Versions](docs/workflow/ruby_gem.md#prereleases), such as `1.2.0.rc1`, are marked as prereleases.
- [Prerelease Channels](docs/workflow/ruby_gem.md#prerelease-channels) publish a prerelease from each passing build.
- [GitHub-Only Releases](docs/workflow/ruby_gem.md#github-only-releases) skip RubyGems.
- [Release Assets](docs/assets.md), such as installers or archives, are attached to the GitHub Release next to the gem.
- [Files Built Elsewhere](docs/download.md), in other jobs, in earlier releases, or on the web, go into the gem or become release assets.
- [Archive Checks](docs/packages.md#content-audit) compare the files in the gem with Git and with your own list before it is published.
- [Container Images](docs/containers.md) push `docker save` release assets to registries.
- [Build Provenance](docs/actions/release.md#build-provenance) can sign gems, release files, and, from 0.13.0, container images.
- [SBOMs](docs/assets.md#sbom), from 0.13.0, list what is in a release. The library [generates one](docs/assets.md#generated-sbom), with the operating system packages of [container images](docs/assets.md#images-in-a-generated-sbom) and the [files that you include](docs/assets.md#include-your-own-files), or uses [yours](docs/assets.md#sbom-of-your-build). It attaches the SBOM to the GitHub Release, and can [sign it](docs/actions/release.md#sbom-attestation) for the published files and images.
- [Verification](docs/publisher.md#visibility-check) checks that RubyGems has the exact gem. If the release was signed, anyone can check its [signature](docs/actions/release.md#build-provenance) and, from 0.13.0, its [SBOM](docs/actions/release.md#sbom-attestation) with `gh`.
- [Hooks and Project Commands](docs/workflow/hooks.md) add your own steps. Hooks run your Ruby code before or after release steps. [Commands](docs/actions/release.md#inputs) and [custom callbacks](docs/usage.md#custom-callbacks) replace steps. Callbacks can also [send notifications](docs/tasks.md#success-and-failure) when a release succeeds or fails.
- [Testing a Release](docs/testing.md) runs your real release tasks in a throwaway project, without publishing anything.
- [Pinned Runners and Containers](docs/actions/release.md#runner-and-container) choose where the release job runs.
- [Custom Jobs](docs/actions/action.md) run the release as a step of your own job.
- [Replaceable Objects](docs/usage.md#object-overrides) change how the [version](docs/usage.md#version-objects) is stored, how the [changelog](docs/usage.md#changelog-objects) is written, and how the gem is [built](docs/packages.md) and [published](docs/publisher.md). You can also replace the [release host](docs/workflow/ruby_gem.md#release-host), or turn off GitHub Releases with `host: nil`. GitHub Actions is the only built-in [CI platform](docs/execution.md). Others need their own adapter and pipeline.

Custom publication callbacks must keep the [documented order and artifact checks](docs/usage.md#custom-callbacks).

For complete examples, see [releasing ruby-gem-release itself](examples/self_release/README.md), [lifecycle hooks](examples/lifecycle_hooks/README.md), and [GitLab and semantic releases](examples/gitlab_semantic_release/README.md).

## Documentation

- [Releases as Code Design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md): the behavior this library shares with the others, and [Design](DESIGN.md): how this one differs.
- [Detailed Usage](docs/usage.md): the Ruby API, version objects, and changelog objects.
- [Configuration File](docs/configuration.md): release settings in `rgr.json`.
- [GitHub Actions Release Workflow](docs/actions/release.md) and [Composite Release Action](docs/actions/action.md): inputs, dry runs, and recovery.
- [Standard Workflow](docs/workflow/ruby_gem.md), [Semantic Releases](docs/workflow/semantic_ruby_gem.md), and [Reviewed Releases](docs/workflow/reviewed_ruby_gem.md).
- [Versions and Version References](docs/versions.md) and [Changelogs](docs/changelogs.md): the files that a release edits.
- [Lifecycle Hooks](docs/workflow/hooks.md) and [Custom Callbacks](docs/tasks.md): extra and replaced release steps, with the [execution context](docs/execution.md) and [release](docs/release.md) that they receive.
- [Trusted Publishing Setup](docs/trusted_publishing.md): add and list RubyGems trusted publishers, and [RubyGems Credentials](docs/workflow/ruby_gems_credentials.md): how a release logs in.
- [Release Assets](docs/assets.md), [Downloads](docs/download.md), and [Container Images](docs/containers.md).
- SBOMs, from 0.13.0: [configure](docs/assets.md#sbom) or [generate one](docs/assets.md#generated-sbom), and [sign and verify it](docs/actions/release.md#sbom-attestation).
- [Packages](docs/packages.md), [Publishers](docs/publisher.md), [Git](docs/source_control/git.md), [GitHub Releases](docs/release_host/github.md), and [Release Environment](docs/workflow/environment.md): the Ruby objects behind each step.
- [Updating Markdown Sections](docs/markdown.md): edit README sections during a release.
- [Testing Custom Workflows](docs/testing.md): test a release configuration locally.
- [Upgrading](UPGRADING.md): breaking changes and migration steps. Upgrade the gem and pinned workflow or action together.

## Contributing

See [Contributing](CONTRIBUTING.md), [Design](DESIGN.md), [Releasing](RELEASING.md), [Upgrading](UPGRADING.md), [Agent Instructions](AGENTS.md), and the [Changelog](CHANGELOG.md).

## License

Distributed under the [MIT License](LICENSE.txt).
