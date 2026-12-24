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

Your branch rules must allow the workflow to push release commits and tags ([branch permissions](RELEASING.md#one-time-setup)). Run your tests, review the changes, then dispatch from your default branch. Dispatching starts a real release. With required reviewers, it waits for approval.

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

## Extending the Workflow

Replace only what you need.

- **Project conventions:** choose [version objects](docs/usage.md#version-objects) and [changelog formats](docs/usage.md#changelog-objects), or write your own.
- **Extra steps:** add [lifecycle hooks](docs/workflow/hooks.md) for checks, file edits, publication observers, and notifications.
- **Custom callbacks:** replace [validation, preparation, publication, and notifications](docs/tasks.md). Callbacks receive an [execution context](docs/execution.md).
- **Semantic releases:** use [Conventional Commits, versions from release history, and generated notes](docs/workflow/semantic_ruby_gem.md).
- **Release assets:** attach [project-built files](docs/assets.md) next to the gem, including [files built by other jobs](docs/download.md).
- **SBOM:** attach and sign the [software bill of materials](docs/assets.md#sbom) that the release generates or your build writes.
- **Container images:** push `docker save` release assets to [container registries](docs/containers.md).
- **Packages and registries:** override [how the gem is built](docs/packages.md) or [where it is published](docs/publisher.md).
- **Release host:** replace or turn off [GitHub Release creation](docs/workflow/ruby_gem.md#release-host).
- **CI platforms:** supply an [execution provider](docs/execution.md). GitHub Actions is the only built-in platform. Others need their own adapter and pipeline.
- **Your own job:** use the [composite action](docs/actions/action.md) as a step.
- **Testing:** use [RSpec helpers and local publishing stand-ins](docs/testing.md).

Custom publication callbacks must keep the [documented order and artifact checks](docs/usage.md#custom-callbacks).

For complete examples, see [releasing ruby-gem-release itself](examples/self_release/README.md) and [GitLab and semantic releases](examples/gitlab_semantic_release/README.md).

## Documentation

- [Releases as Code Design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md): the behavior this library shares with the others, and [Design](DESIGN.md): how this one differs.
- [Detailed Usage](docs/usage.md): the Ruby API, version objects, and changelog objects.
- [Configuration File](docs/configuration.md): release settings in `rgr.json`.
- [GitHub Actions Release Workflow](docs/actions/release.md) and [Composite Release Action](docs/actions/action.md): inputs, dry runs, and recovery.
- [Standard Workflow](docs/workflow/ruby_gem.md), [Semantic Releases](docs/workflow/semantic_ruby_gem.md), and [Reviewed Releases](docs/workflow/reviewed_ruby_gem.md).
- [Lifecycle Hooks](docs/workflow/hooks.md) and [Custom Callbacks](docs/tasks.md): extra and replaced release steps.
- [Trusted Publishing Setup](docs/trusted_publishing.md): add and list RubyGems trusted publishers.
- [Release Assets](docs/assets.md), [Downloads](docs/download.md), and [Container Images](docs/containers.md).
- [Updating Markdown Sections](docs/markdown.md): edit README sections during a release.
- [Testing Custom Workflows](docs/testing.md): test a release configuration locally.
- [Upgrading](UPGRADING.md): breaking changes and migration steps. Upgrade the gem and pinned workflow or action together.

## Contributing

See [Contributing](CONTRIBUTING.md), [Design](DESIGN.md), [Releasing](RELEASING.md), [Upgrading](UPGRADING.md), [Agent Instructions](AGENTS.md), and the [Changelog](CHANGELOG.md).

## License

Distributed under the [MIT License](LICENSE.txt).
