# GitHub Actions Release Workflow

Reference for the reusable workflow [`.github/workflows/release.yml`](../../.github/workflows/release.yml). For setup, see [Usage](../../README.md#usage). To control the runner, environment, permissions, and concurrency yourself, use the [Composite Action](action.md).

To pin by commit, use a release tag's commit with the tag in a comment, such as `dblock/ruby-gem-release/.github/workflows/release.yml@<commit> # vX.Y.Z`. That locks both this workflow and the actions it runs with release credentials. RubyGems Trusted Publishing accepts any ref of this repository.

## Inputs

Set these under `with:`. Only `ruby-version` is required.

| Input                       | Type    | Default                                                 | Behavior                                                                                                                                                                                                                                                                                                                                                                  |
| ---                         | ---     | ---                                                     | ---                                                                                                                                                                                                                                                                                                                                                                       |
| `ruby-version`              | String  | Required                                                | Ruby version used to validate and build.                                                                                                                                                                                                                                                                                                                                  |
| `version`                   | String  | Empty                                                   | Release version, as `MAJOR.MINOR.PATCH` or a prerelease such as `1.2.0.beta1`, no leading zeros. A declared [prerelease channel](../workflow/ruby_gem.md#prerelease-channels), such as `next`, releases a channel build. A [tag-only release](../workflow/ruby_gem.md#tag-only-releases) needs a version, unless it is semantic. See [Release Version](#release-version). |
| `commit`                    | String  | Empty                                                   | Full SHA of an earlier commit of the dispatched branch to release. Empty releases the newest. From 0.13.0. See [Release an Earlier Commit](#release-an-earlier-commit).                                                                                                                                                                                                   |
| `gemspec`                   | String  | Empty                                                   | Gemspec path. Defaults to the only gemspec in the root; fails if there are none or several.                                                                                                                                                                                                                                                                               |
| `gemfile`                   | String  | `Gemfile`                                               | Gemfile for Bundler and every release step. See [Release Gemfile](#release-gemfile).                                                                                                                                                                                                                                                                                      |
| `rubygems-owner`            | String  | Empty                                                   | Your numeric RubyGems account ID. Required only for a gem's first release.                                                                                                                                                                                                                                                                                                |
| `timezone`                  | String  | `UTC`                                                   | Timezone for the release date and Git timestamps. See [Timezone](#timezone).                                                                                                                                                                                                                                                                                              |
| `runs-on`                   | String  | `ubuntu-latest`                                         | GitHub-hosted runner label for the job. See [Runner and Container](#runner-and-container).                                                                                                                                                                                                                                                                                |
| `container`                 | String  | Empty                                                   | Container image for the job, such as one pinned by digest. Empty runs on the runner itself.                                                                                                                                                                                                                                                                               |
| `system-setup-command`      | String  | Empty                                                   | Trusted `sh` command that installs system packages first, before checkout, without the token or `ACTIONS_*` variables.                                                                                                                                                                                                                                                    |
| `environment`               | String  | `release`                                               | The [GitHub environment](#require-approval-for-a-release) of the job, from 0.13.0. Empty is `release` too.                                                                                                                                                                                                                                                                |
| `prepare-artifacts-command` | String  | Empty                                                   | Trusted command that prepares explicitly chosen input archives after setup, before capture.                                                                                                                                                                                                                                                                               |
| `artifacts`                 | String  | Empty                                                   | Extra paths to preserve before publication, one per line, in addition to the defaults.                                                                                                                                                                                                                                                                                    |
| `validate-command`          | String  | `bundle exec rake release:validate`                     | Checks the prepared release files, before tests and the release commit. Must exit nonzero on failure.                                                                                                                                                                                                                                                                     |
| `prepare-command`           | String  | `bundle exec rake release:prepare`                      | Updates release files before tests.                                                                                                                                                                                                                                                                                                                                       |
| `test-command`              | String  | `bundle exec rake`                                      | Tests the prepared release before publication.                                                                                                                                                                                                                                                                                                                            |
| `publish-command`           | String  | `bundle exec rake release:publish`                      | Commits, builds, tags, publishes to RubyGems, pushes, and creates a GitHub Release.                                                                                                                                                                                                                                                                                       |
| `bump-command`              | String  | `bundle exec rake release:bump`                         | Prepares, commits, and pushes the next development version.                                                                                                                                                                                                                                                                                                               |
| `success-command`           | String  | `bundle exec rake release:success`                      | Runs after publication and the version bump succeed.                                                                                                                                                                                                                                                                                                                      |
| `failure-command`           | String  | `bundle exec rake release:failure`                      | Runs after a failure, once Ruby is set up.                                                                                                                                                                                                                                                                                                                                |
| `git-user-name`             | String  | `github-actions[bot]`                                   | Author name for release and version bump commits.                                                                                                                                                                                                                                                                                                                         |
| `git-user-email`            | String  | `41898282+github-actions[bot]@users.noreply.github.com` | Author email for release and version bump commits.                                                                                                                                                                                                                                                                                                                        |
| `attestations`              | String  | Empty                                                   | Space- or comma-separated attestation kinds to make before publication. The kinds are `build-provenance` and `sbom`. See [Build Provenance](#build-provenance) and [SBOM Attestation](#sbom-attestation).                                                                                                                                                                 |
| `dry-run`                   | Boolean | `false`                                                 | Checks, tests, and builds the release. Pushes and publishes nothing. See [Dry Run](#dry-run).                                                                                                                                                                                                                                                                             |

The author name and email must be nonempty single lines. They affect commit authorship only.

### Release Prerequisites

Every release runs `bundle exec rake release:workflow:preflight` after capture, so missing permissions fail before any edit, push, or publication. See [Preflight](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#preflight). It checks:

- **Trusted Publishing:** it gets a RubyGems credential as publication does, with `rubygems-owner` when set. Success means the caller granted `id-token: write` and a trusted publisher matches the repository, workflow, and environment. The job prints the token claims and credential scopes, or the claims RubyGems rejected. The credential is masked, expires in 15 minutes, and is never used. A [GitHub-only release](../workflow/ruby_gem.md#github-only-releases) skips this check.
- **Push access:** `git push --dry-run` to the release branch fails without `contents: write`. On a rerun from the source commit of a tagged release on the branch, the dry run pushes the branch's own head instead.
- **Repository rules:** it reads the [rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets) for the release branch and the `vVERSION` tag. Branch rules that require pull requests, status checks, signed commits, deployments, or a merge queue, or that restrict updates, fail the check. So do tag rules that restrict creation or require signatures. Rules the token can bypass are fine, but a bypass for pull requests only does not count.
- **Branch updates:** if branch rules fail the check, the error says whether a [release through a pull request](#release-through-a-pull-request) satisfies them. It also offers a [tag-only release](../workflow/ruby_gem.md#tag-only-releases), which needs no push access to the branch, so only its tag is checked.
- **Reviewed releases:** a [reviewed release](../workflow/reviewed_ruby_gem.md) pushes nothing, so it skips the push access and rules of the branch and tag. It only checks that the token has `contents: write` when it creates a GitHub Release.
- **Classic branch protection:** it needs admin access to read, so the check only warns, with the same advice. A dry run cannot confirm that the token may push there, and a refused push fails after publication.
- **Pull requests:** a [release through a pull request](#release-through-a-pull-request) checks its tag and the rules that apply when the `release/` branch is created. It also checks that no branch named `release` is in the way, that the pull request of the last release is merged, and that GitHub Actions may create pull requests. The token usually cannot read that last setting, so the check then only warns.
- **Container registries:** with [`containers:`](../containers.md), it logs in to each registry and lists its tags.

It cannot confirm that the publisher belongs to this gem, or that RubyGems will accept the package.

The release branch is the default branch, or the [listed branch](../workflow/ruby_gem.md#branches) the run was dispatched from. A channel build after CI uses the branch that CI ran on.

### Dry Run

Set `dry-run: true` to rehearse a release in the same job, and in the `release` environment unless you [choose another](#require-approval-for-a-release). It checks the [prerequisites](#release-prerequisites), validates, prepares, tests, builds the gem and any release assets, checks the [SBOM](../assets.md#sbom), and uploads them as a `dry-run-release-gem-*` workflow artifact. It publishes nothing. See [Dry Run](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#dry-run).

The `prepare-artifacts-command`, `validate-command`, `prepare-command`, and `test-command` commands run in a dry run. So do the [lifecycle hooks](../workflow/hooks.md) through `preserve` and the assets package command. None of them may push or publish.

A dry run signs nothing and does not list what would be attested. It does not check the limit of 1024 files and images, or that attested file names are distinct and have no whitespace, and it does not print the image digests.

A dry run needs what a release needs up to publication. It fails when there is nothing to release, and a reviewed release needs its signed tag. It also catches setup output, such as `vendor/bundle`, that `.gitignore` is missing. To dispatch dry runs, add a boolean input:

```yaml
on:
  workflow_dispatch:
    inputs:
      dry-run:
        description: Build and check the release without publishing it.
        type: boolean
        default: false

jobs:
  release:
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.12.0
    with:
      ruby-version: '3.3'
      dry-run: ${{ inputs.dry-run }}
```

Then run `gh workflow run release.yml -f dry-run=true`.

### Release an Earlier Commit

A dispatched release releases the newest commit of the branch. From 0.13.0, the `commit` input releases an earlier one, such as the commit that a [dry run](#dry-run) checked:

```yaml
on:
  workflow_dispatch:
    inputs:
      version:
        description: Version to release.
        type: string
        required: true
      commit:
        description: Full SHA of an earlier commit to release; empty releases the newest.
        type: string

jobs:
  release:
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.13.0
    with:
      ruby-version: '3.3'
      version: ${{ inputs.version }}
      commit: ${{ inputs.commit }}
```

Then run `gh workflow run release.yml -f version=1.2.3 -f commit=SHA`.

- It needs a [tag-only release](../workflow/ruby_gem.md#tag-only-releases) or a [channel build](../workflow/ruby_gem.md#prerelease-channels). Any other release starts at the head of its branch, so capture refuses the input before any edit. A [reviewed release](../workflow/reviewed_ruby_gem.md) refuses it too.
- It needs a manual dispatch. A channel build that `workflow_run` starts already releases the commit that CI tested.
- The commit must be a full lowercase SHA in the history of the dispatched branch. Otherwise the release stops before it runs any code of the project, and runs no `failure-command`.
- The release belongs to the dispatched branch, and its version is compared as in any other release. The branch does not move.
- To finish a failed release, give the commit that it was made from. When the version is already released from another commit, the release stops before any edit.
- A channel does not build a commit that a newer build of the channel already includes, or one without the code of the highest stable release of the branch. A commit that already has a build keeps it.
- The workflow files come from the head of the branch. The Rakefile, `rgr.json`, the lockfile, and the rest of the project come from the commit. Its lockfile must have ruby-gem-release 0.13.0 or later, because an older version does not know the input.
- Jobs that build files for the release must check out the same commit. Your own jobs, and your own steps before the [composite action](action.md), run before the check. Before they run code of the commit, they must check that it is in the history of the branch, for example with `git merge-base --is-ancestor "$COMMIT" "$GITHUB_SHA"` after a checkout with `fetch-depth: 0`.
- `GITHUB_SHA` is still the head of the branch, and so is the commit that [attestations](#build-provenance) name. The tag is on the released commit, or on the release commit on top of it.
- A dry run accepts the input and makes the same checks.

### Require Approval for a Release

Required reviewers on `release` hold every run, including dry runs and [channel builds](../workflow/ruby_gem.md#prerelease-channels). From 0.13.0, the `environment` input chooses the environment. In this caller workflow, every run waits except a dry run. The example leaves out `permissions`, so keep the ones that your workflow already grants.

```yaml
on:
  workflow_dispatch:
    inputs:
      dry-run:
        description: Build and check the release without publishing it.
        type: boolean
        default: false

jobs:
  release:
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.13.0
    with:
      ruby-version: '3.3'
      dry-run: ${{ inputs.dry-run }}
      environment: ${{ inputs.dry-run && 'release' || 'versioned-release' }}
```

**Create the environment before you name it.** GitHub creates a missing environment without any protection, and ruby-gem-release does not check it, so a release would run without approval. On the Free, Pro and Team plans, GitHub offers required reviewers only for public repositories.

1. In **Settings > Environments**, which needs admin access, create `versioned-release`.
2. Add the required reviewers, and turn on **Prevent self-review**.
3. Turn off **Allow administrators to bypass configured protection rules**.
4. Allow deployments from your release branches only, here and in `release`.
5. Leave `release` without required reviewers.
6. If you publish to RubyGems, add a [trusted publisher](../trusted_publishing.md) with the environment `versioned-release`: `bundle exec rake release:trust:add ENVIRONMENT=versioned-release`.
7. Decide whether to keep the RubyGems publisher for `release`. While it exists, a run in `release` can publish without approval. Without it, dry runs and RubyGems channel builds in `release` fail, because they check or use it.

Check the settings, and check them again before a release if others can change them:

```sh
gh api repos/acme/widget/environments/versioned-release \
  --jq '{can_admins_bypass, deployment_branch_policy, protection_rules}'
```

`can_admins_bypass` must be `false`, and `protection_rules` must have a `required_reviewers` rule with your reviewers and `prevent_self_review` set to `true`.

A publisher that names no environment accepts every environment, so it does not enforce the approval.

The job waits before its first step, so nothing is built or checked before the approval. Do a [dry run](#dry-run) first. It does not check the publisher for `versioned-release`.

While a release waits:

- Do not merge to its branch. A release that pushes to the branch stops after the approval if the branch has moved, and you must dispatch it again.
- Other releases and dry runs of the repository wait too, but not channel builds after CI.

GitHub compares accounts, not people. The approval also guards only this job. Someone with write access can still push a tag, or run an edited workflow that names another environment. Only RubyGems checks the environment, through its publisher.

### Release Validation

Validation runs after the version and changelog are updated, so it checks the edited files. It must not change them. It fails if the changelog is malformed, or has no pending notes and no heading for this version. An existing heading lets you rerun a release. Without a changelog, validation passes. Custom changelog classes implement `pending?` and `released?(version)`, or you supply a `validate:` callback.

A custom `validate-command` fails by exiting nonzero. A Ruby callback fails by raising or returning `false`. A failure skips all later steps and runs `failure-command` if Ruby is set up.

### Release Version

Set `version: '1.2.3'` to release that version instead of the checked-in one. A RubyGems prerelease such as `1.2.0.rc1` releases a [prerelease](../workflow/ruby_gem.md#prereleases). The [exact version](../workflow/ruby_gem.md#exact-build-version) of a channel build, such as `1.2.0.pre.next.3`, makes that build. The standard workflow writes the version with the version object's `set!` before updating the changelog, and the next development version is bumped from it. Callbacks still see the original gemspec version.

To pick the version at dispatch time, add a string `version` input to `workflow_dispatch` and pass `version: ${{ inputs.version }}`, as in [Usage](../../README.md#2-add-the-release-workflow).

A run that `workflow_run` starts, such as after CI, accepts only a [channel build](../workflow/ruby_gem.md#channel-caller-workflow).

A custom `prepare-command` or callback must apply the selected version; a mismatched prepared gemspec fails before publication. Custom version objects implement `read`, `set!`, and `increment!`.

### Release Gemfile

To keep `ruby-gem-release` out of your normal bundle, put it in a separate Gemfile that loads the main one, and pass it as `gemfile:`:

```ruby
# gemfiles/release.gemfile
eval_gemfile '../Gemfile'

gem 'commonmarker', '~> 2.10', require: false
gem 'ruby-gem-release', '0.11.0', require: false # the release of your pinned workflow
```

The workflow sets `BUNDLE_GEMFILE` for the whole job, so every step, including `test`, uses this bundle. Keep the gem and the pinned workflow on the same release. Commit or ignore the lockfile Bundler writes next to it; an untracked lockfile fails the clean-checkout check. In your Rakefile, install the release tasks only when the gem is in the active bundle, so the main bundle works without it:

```ruby
if Gem.loaded_specs.key?('ruby-gem-release')
  require 'ruby-gem-release/workflow/ruby_gem'
  require 'ruby-gem-release/changelog'

  RubyGemRelease::Workflow::RubyGem.new(
    version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
    changelog: RubyGemRelease::Changelog::KeepAChangelog.new
  ).install_tasks
end
```

Prefer this to `rescue LoadError`, which also hides a real load failure in the gem or its dependencies and silently drops the release tasks.

### Timezone

Set `timezone: America/New_York` to use Eastern Time, including daylight saving. The default is UTC. It sets the release date, recorded once as `RELEASE_DATE`, and the timezone of Git commit times. GitHub and RubyGems timestamps are not affected.

Use a name from `/usr/share/zoneinfo`. Unknown names, empty values, fixed offsets, and paths fail before anything is prepared.

### Success and Failure Callbacks

Both do nothing unless you register callbacks. `success` runs after publication and the version bump succeed. `failure` runs after a failed step, once Ruby is set up. Its callback gets a `RubyGemRelease::ReleaseFailure` with the failed phase, the Ruby exception if there is one (failures reported only by GitHub Actions have none), and the execution context, whose release may be missing. `failure` can't run if the job fails before Ruby setup or is blocked by environment protection.

### Runner and Container

By default the release job runs on `ubuntu-latest`. To release on the same environment as your CI, pin the runner label with `runs-on`, such as `ubuntu-24.04` or a larger runner, and run the job in a container image with `container`. The label must name a GitHub-hosted runner: the job fails on a self-hosted runner before checkout. Pin the image by digest. An empty `container` runs the job on the runner itself.

A minimal image may lack what the release needs. Checkout needs Git 2.18 or later; otherwise it downloads the files without Git history and the release fails. [`ruby/setup-ruby`](https://github.com/ruby/setup-ruby) installs prebuilt Rubies, so the image must be close to the runner's: the same Ubuntu release as `runs-on`, with `libssl`, `libyaml`, and `libgmp`. Release commands run with Bash, capture checks the timezone, and GitHub API calls go through `gh`, so the image also needs `bash`, `tzdata`, and `gh`. The image must use the GNU C library, because GitHub runs JavaScript actions such as checkout with its own Node runtime inside the container.

Install missing packages with `system-setup-command`. `sh -eu` runs it first in the job, as the container's user, before checkout, so it cannot call a file from your repository. It gets no repository token and no `ACTIONS_*` runner variables, such as the OIDC request token. It can still change later steps, for example through `GITHUB_ENV`, so it must be trusted. A failure stops the job before any release step and runs no callbacks. See [Setup Commands](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#setup-commands). For example:

```yaml
jobs:
  release:
    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v0.12.0
    with:
      ruby-version: '3.3'
      runs-on: ubuntu-24.04
      container: ubuntu:24.04@sha256:<digest>
      system-setup-command: apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates gh git libgmp10 libssl3t64 libyaml-0-2 tzdata
```

When an image defines no `PATH`, the job keeps the search path the container starts with. Steps run as the image's user, usually root. A [dry run](#dry-run) uses the same runner, container, and setup, so use one to check them before a release.

## Permissions and Authentication

| Permission             | Needed for                                                                                                        |
| ---                    | ---                                                                                                               |
| `contents: write`      | Pushing and creating the GitHub Release.                                                                          |
| `id-token: write`      | Trusted Publishing and attestations. A GitHub-only release without attestations does not need it.                 |
| `actions: read`        | [Verifying the recovery artifact](#recovery-artifacts) and [artifact downloads](../download.md#credentials).      |
| `attestations: write`  | [Build provenance](#build-provenance) and [SBOM attestations](#sbom-attestation).                                 |
| `packages: write`      | Pushing [container images](../containers.md) to `ghcr.io`.                                                        |
| `pull-requests: write` | Opening the [release pull request](#release-through-a-pull-request), with `branch-updates` set to `pull-request`. |

Set up the `release` environment, or [another one](#require-approval-for-a-release), and the trusted publisher as in [Usage](../../README.md#3-enable-trusted-publishing). You don't store a RubyGems API key.

After setup, anyone with write access can [dispatch the workflow](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow), even in personal repositories. To require approval, see [Maintainer-Approved Publication](../../RELEASING.md#maintainer-approved-publication).

`release:publish` logs in to RubyGems just before publishing, with a short-lived key from [`RubyGemsCredentials`](../workflow/ruby_gems_credentials.md). It sends `rubygems-owner` for a new gem. The key is exported as `RUBYGEMS_API_KEY`, `BUNDLE_GEM__PUSH_KEY`, and `GEM_HOST_API_KEY`; `~/.gem/credentials` is not touched. A [custom publication command](../workflow/ruby_gems_credentials.md#custom-publication-commands) must use these variables, and a `publish-command` override that skips `release:publish` must log in itself. [Custom publishers](../publisher.md) can override the login.

The workflow sets `GH_TOKEN` during preparation, preservation, artifact verification, publication, and the version bump, so preparation commands and hooks can read it. Branch rules must allow fast-forward pushes; force-push and deletion restrictions can stay.

### Release Through a Pull Request

With [`branch-updates` set to `pull-request`](../workflow/ruby_gem.md#releases-through-pull-requests), a release pushes its tag, and a pull request brings its commits to the branch.

1. Grant `pull-requests: write` in your release workflow, next to `contents: write`.
2. In **Settings > Actions > General**, turn on **Allow GitHub Actions to create and approve pull requests**. An organization can turn this off for its repositories.
3. Run the release. Then review and merge the pull request `Release X.Y.Z`.

Your rules must let the job create the tag and the `release/` branch. For rules that require status checks on that branch, turn on **Do not require status checks on creation**.

GitHub holds the CI of this pull request until someone with write access approves it. The URL is in the job log and in the `pull-request` output of the workflow and of the action. A [tag-only release](../workflow/ruby_gem.md#tag-only-releases) needs neither the permission nor the setting.

## Execution

Releases share one concurrency group per repository, so a new release waits rather than canceling a running one. Runs of a [prerelease channel](../workflow/ruby_gem.md#prerelease-channels) queue apart.

1. **Capture:** records the checkout, gemspec, version, and date. The checkout must be clean: changed, staged, or untracked files fail with their paths. [Ignore what Ruby setup writes](../../README.md#1-configure-your-gem). Tracked dependency files are not allowed.
2. **Preflight:** checks the [prerequisites](#release-prerequisites).
3. **Prepare, validate, test:** files changed by `prepare-command` are staged, then validated and tested. Publication rejects any later change instead of committing it. A failure before the release commit [restores the edited files](#failed-releases). Custom bump callbacks wrap edits in `git.stage_changes!`, as in [Detailed Usage](../usage.md#custom-callbacks).
4. **Preserve:** commits, builds, and tags locally, then uploads [recovery artifacts](#recovery-artifacts) and verifies them, and [attests](#build-provenance) the files when asked. This must succeed before `publish-command` and `bump-command`.
5. **Publish, bump, notify:** any failure stops later steps.

### Failed Releases

When anything before the release commit fails, the files that `release:prepare` edited are restored. New files and other changes are left in the checkout and listed. A custom `prepare-command` that does not run `release:prepare` restores nothing.

A new release must start from the latest commit of the default branch, or of a [listed branch](../workflow/ruby_gem.md#branches). A [tag-only release](../workflow/ruby_gem.md#tag-only-releases) can start from an earlier commit, and so can one [through a pull request](#release-through-a-pull-request). To finish a tag-only release or a channel build after the branch moved, rerun it, or dispatch it with its source commit as the [`commit` input](#release-an-earlier-commit). Commands must be safe to rerun. A rerun reuses a matching release commit and tag without rewinding later remote commits. Conflicting tags and unrelated branch changes fail. See [Verify and Recover](../../RELEASING.md#verify-and-recover).

To publish reviewed commits, stable branches, existing signed tags, or package collections, use the [reviewed workflow](../workflow/reviewed_ruby_gem.md). Its explicit inputs go in `prepare-artifacts-command` and `artifacts`, or in [`download:`](../download.md).

## Command Environment

Commands run with `bash -euo pipefail`. An override replaces the whole step and must do its work; registered callbacks don't run unless your command calls them. To turn off only GitHub Releases, set `host: nil` (or drop `github.publish!` from custom callbacks) rather than overriding `publish-command`.

| Variable                          | Availability                       | Meaning                                                                                               |
| ---                               | ---                                | ---                                                                                                   |
| `INPUT_VERSION`                   | All phases                         | Optional selected release version, prerelease channel name, or exact version of a channel build.      |
| `RELEASE_FINISH_VERSION`          | After capture                      | Version that a new run of a semantic release finishes, when the release pushes only its tag.          |
| `INPUT_GEMSPEC_PATH`              | All phases                         | Optional gemspec path supplied by the caller.                                                         |
| `GEMSPEC_PATH`                    | After capture                      | Selected absolute gemspec path.                                                                       |
| `GEMSPEC_VERSION`                 | After capture                      | Gemspec version captured before preparation, retained across callbacks.                               |
| `RELEASE_CHANNEL_VERSION`         | After capture                      | Gem version of a prerelease channel run, such as `0.2.0.pre.next.14`, or empty.                       |
| `SOURCE_REF`                      | Provider-neutral                   | Source Git ref; GitHub uses `GITHUB_REF` instead.                                                     |
| `SOURCE_COMMIT`                   | After capture                      | Source commit hash captured before release preparation.                                               |
| `RELEASE_VERSION`                 | After resolution                   | Prepared version to publish.                                                                          |
| `RELEASE_DATE`                    | After capture                      | Date captured once in the configured timezone, as `YYYY-MM-DD`.                                       |
| `RELEASE_DATA_DIR`                | After capture                      | Artifacts and private task data; maps to `RUNNER_TEMP` on Actions, not the checkout.                  |
| `RELEASE_STATE_FILE`              | After capture                      | Private invocation-specific JSON file for callback data.                                              |
| `RELEASE_COMMAND`                 | Commands                           | Configured shell command for the current phase.                                                       |
| `RELEASE_STEP_ID`                 | Commands                           | Current enclosing Actions step ID.                                                                    |
| `RELEASE_STEPS_JSON`              | Commands                           | JSON snapshot of previously observed Actions steps.                                                   |
| `RELEASE_FAILED_STEP_ID`          | Failure callback                   | Failed step or task ID, or `unknown`.                                                                 |
| `RELEASE_AUTH_MODE`               | After resolution                   | Publisher authentication strategy, or empty for existing credentials.                                 |
| `DEFAULT_BRANCH`                  | All phases                         | Repository default branch.                                                                            |
| `GIT_USER_NAME`, `GIT_USER_EMAIL` | All phases                         | Configured checkout-local commit identity.                                                            |
| `RUBYGEMS_OWNER_ID`               | All phases                         | Optional numeric RubyGems account ID for owner-bound authentication.                                  |
| `TZ`                              | All phases                         | Configured timezone; defaults to `UTC`.                                                               |
| `SOURCE_DATE_EPOCH`               | After capture                      | Source commit timestamp for reproducible packages. `prepare-artifacts-command` gets it too.           |
| `GH_TOKEN`                        | Prepare, preserve, verify, publish | GitHub Actions token for generated notes, downloads, artifact verification, and hosted releases.      |
| `RELEASE_ATTESTATIONS`            | Publish                            | Attestation kinds this attempt made for the release files, such as `build-provenance sbom`, or blank. |
| `RELEASE_ATTESTATION_URL`         | Publish                            | URL of the build provenance attestation, or empty without one.                                        |
| `RELEASE_SBOM_ATTESTATION_URL`    | Publish                            | URL of the SBOM attestation, or empty without one.                                                    |

GitHub also sets variables such as `GITHUB_REPOSITORY` and `RUNNER_TEMP`. See [Execution Context](../execution.md), [`Tasks`](../tasks.md), and [`Workflow::Environment`](../workflow/environment.md).

## Recovery Artifacts

Before publishing, the workflow must upload `release.gem` (the built gem), `release.json` (its name, version, and digest), `release.bundle` (the release commit and tag), and `release-assets/` (any [release assets](../assets.md), [SBOM](../assets.md#sbom), and inventory). They are kept 30 days as `release-gem-VERSION-RUN_ID-RUN_ATTEMPT`, for manual inspection; nothing restores them.

`bundle exec rake release:workflow:verify_artifact` then downloads the upload again and checks that it belongs to this run and attempt and holds the same bytes. A missing or partial upload stops the release before anything is published. GitHub may not show a new upload at once, so an artifact that is not found is read up to 6 times, 5 seconds apart. Extra `artifacts` paths are kept but not compared. It needs `actions: read`.

### Default Branch Advanced During Publication

Do not merge into the default branch while a release runs. If the branch moves before tagging, the release stops before publishing. If it moves after that, the gem is published but the push fails with `Default branch advanced; start a new release`, leaving no tag, release commit, GitHub Release, or next development version. The same applies to a listed branch, which the message names.

Rerunning won't fix this: each run makes a new release commit, and tagging needs the branch at the source commit. Recover by hand from the artifacts, replacing `1.2.3`, `example`, `RUN_ID`, and `ATTEMPT`:

**Step 1.** Download the failed run's artifacts and confirm RubyGems published the preserved archive:

```sh
gh run download RUN_ID -n release-gem-1.2.3-RUN_ID-ATTEMPT -D release-artifacts
jq -r .sha256 release-artifacts/release.json
curl -s https://rubygems.org/api/v1/versions/example.json | jq -r '.[] | select(.number == "1.2.3") | .sha'
```

The digests must match. If they differ, or the version is missing, stop and investigate instead.

**Step 2.** Import the release commit and tag from the bundle, and push the tag. It points at the release commit, whose parent is the dispatched source commit:

```sh
git fetch release-artifacts/release.bundle 'refs/tags/v1.2.3:refs/tags/v1.2.3'
git push origin refs/tags/v1.2.3
```

**Step 3.** Merge the release commit into the default branch through a pull request, resolving conflicts with the changes merged during the release. Do not rewrite or move the tag.

```sh
git switch -c release-1.2.3 v1.2.3
git push origin release-1.2.3
gh pr create --head release-1.2.3 --title 'Release 1.2.3'
```

**Step 4.** Create the GitHub Release with the preserved archive under its gem file name, as normal releases attach it. Add the files of `release-artifacts/release-assets/`, if there are any, to the command. Write the released changelog section to `NOTES.md`, or replace `--notes-file NOTES.md` with `--generate-notes`. With [generated release notes](../changelogs.md#github-release-notes), the imported tag keeps them: `git tag -l --format='%(contents:body)' v1.2.3 > NOTES.md` writes them.

```sh
cp release-artifacts/release.gem example-1.2.3.gem
gh release create v1.2.3 --verify-tag --title v1.2.3 --notes-file NOTES.md example-1.2.3.gem
```

**Step 5.** Start the next development iteration in a pull request that increments the version and adds the Next changelog section, as the bump would have.

Do not dispatch the same version again. RubyGems only accepts the identical archive, and a rebuilt release commit would not match the pushed tag.

## Build Provenance

Set `attestations: build-provenance` to attest [build provenance](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations) for every file the release publishes: each gem archive, including every member of a [package collection](../packages.md), any [release assets](../assets.md) with their inventory, any [SBOM](../assets.md#sbom), and any [container images](../containers.md). Unknown kinds fail at capture. It is empty by default. See [Attestations](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#attestations). Grant the job these permissions:

```yaml
permissions:
  actions: read
  attestations: write
  contents: write
  id-token: write
```

[`actions/attest`](https://github.com/actions/attest) signs after the recovery artifact is verified and before `publish-command`, so a failed attestation publishes nothing. GitHub lists the attestation in the job summary. Publication rebuilds the files and fails, before anything is uploaded, if a gem, an asset, or an image differs from the attested names and digests, or if `attestations` asks for a kind that this attempt did not make. One attestation holds at most 1024 files and images. A custom `publish-command` gets `RELEASE_ATTESTATIONS`, `RELEASE_ATTESTATION_URL`, and `RELEASE_SBOM_ATTESTATION_URL`. If it does not run `release:publish`, it must make these checks itself. So must a [custom publish callback](../workflow/ruby_gem.md#custom-attestation-checks). Only the `publish` of the built-in workflows makes them.

A container image is attested by its index digest, under a name such as `ghcr.io/acme/widget`. The digest is computed from the retained image files, so it is known before the image is pushed. A prerelease publishes no image, so none is attested.

Attestations are stored on GitHub, not in the registry. They say which workflow run signed which bytes. The commit that they name is `GITHUB_SHA`, the head of the branch when the run started. With the [`commit` input](#release-an-earlier-commit), that is not the released commit. They do not say how another job built a file that the release only downloaded.

Each attempt signs a new attestation for the files it publishes, so a rerun adds another one for the same digests. Anyone can check a downloaded gem or asset with `gh`. With the reusable workflow, this repository's `release.yml` signs, so name it as the signer:

```sh
gem fetch example -v 1.2.3
gh attestation verify example-1.2.3.gem --repo owner/example --signer-workflow dblock/ruby-gem-release/.github/workflows/release.yml
```

Verify an image by its tag or digest. A private image needs a login to its registry first, such as `docker login ghcr.io`:

```sh
gh attestation verify oci://ghcr.io/acme/widget:1.2.3 --repo owner/example --signer-workflow dblock/ruby-gem-release/.github/workflows/release.yml
```

With the [composite action](action.md), your own workflow signs, so `--repo owner/example` is enough. Add `--signer-workflow owner/example/.github/workflows/release.yml` to require that workflow. Attestations work in public repositories on every plan; private repositories need GitHub Enterprise Cloud. [Local tests](../testing.md) cannot check signing, which needs a GitHub Actions run.

## SBOM Attestation

Set `attestations: build-provenance sbom` to also sign the [SBOM](../assets.md#sbom) of the `sbom` setting, for the same files and images. `sbom` alone signs only the SBOM. It needs the same permissions, and one attestation holds one SBOM. Without the setting, the release stops at capture, before anything changes.

The workflow signs the retained SBOM, which is the file it attaches to the GitHub Release. If any requested kind was not made, the built-in workflows publish nothing. [Custom publication](../workflow/ruby_gem.md#custom-attestation-checks) must check that itself.

A [generated SBOM](../assets.md#generated-sbom) describes the gems, their dependencies, and the operating system packages of [container images](../assets.md#images-in-a-generated-sbom), and what is in the [files that you include](../assets.md#include-your-own-files). An SBOM that your build writes describes what your build put into it. Include the operating system packages of a container image: the library cannot tell that they are missing.

To verify, name the predicate type. It is `https://spdx.dev/Document/v2.3` for SPDX 2.3, with the version from `spdxVersion`, and `https://cyclonedx.org/bom` for CycloneDX:

```sh
gh attestation verify example-1.2.3.gem --repo owner/example --predicate-type https://spdx.dev/Document/v2.3 --signer-workflow dblock/ruby-gem-release/.github/workflows/release.yml
gh attestation verify oci://ghcr.io/acme/widget:1.2.3 --repo owner/example --predicate-type https://spdx.dev/Document/v2.3 --signer-workflow dblock/ruby-gem-release/.github/workflows/release.yml
```

Without `--predicate-type`, `gh` checks build provenance only, so a release signed with `sbom` alone fails that check. Add `--format json` to print the signed SBOM.
