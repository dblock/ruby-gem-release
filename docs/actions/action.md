# Composite Release Action

Reference for [`action.yml`](../../action.yml), a step you add to your own job instead of calling the [reusable workflow](release.md).

## Setup

Add `ruby-gem-release` to your development dependencies, at the version matching your pinned action, and configure the Rakefile as in [Usage](../../README.md#1-configure-your-gem). Upgrade both together.

Save this as `.github/workflows/release.yml`. An action can't set the runner, permissions, environment, or concurrency, so your workflow sets them:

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

concurrency:
  group: ruby-gem-release-${{ github.repository }}
  cancel-in-progress: false

jobs:
  release:
    runs-on: ubuntu-latest
    environment: release
    steps:
      - name: Release Gem
        uses: dblock/ruby-gem-release@v0.12.0
        with:
          ruby-version: '3.3'
          version: ${{ inputs.version }}
          rubygems-owner: ${{ inputs.rubygems-owner }}
```

The action checks out your repository with full history, sets up Ruby with Bundler caching, and runs the same [steps](release.md#execution) as the reusable workflow. Use a GitHub-hosted Ubuntu runner.

Dispatching this workflow starts a real release once environment protection rules pass. Command overrides run with release credentials and must be trusted.

## Inputs and Environment

Inputs, defaults, callbacks, and environment variables match the [workflow reference](release.md#inputs). The differences:

- Set inputs under the step's `with:`. The action has no `runs-on`, `container`, `system-setup-command`, or `environment` input.
- All inputs are strings. `dry-run` takes `'true'` or `'false'`.
- `gemfile` defaults to empty, which keeps any `BUNDLE_GEMFILE` your job already sets. A value is exported for all later steps.
- Inputs are exported through `GITHUB_ENV`, so they stay set for later steps in your job. Line breaks are rejected.
- `timezone` exports `TZ`, which also affects your later steps.
- A `version` that names a [prerelease channel](../workflow/ruby_gem.md#prerelease-channels), such as `next`, or a build of one, such as `1.2.0.pre.next.3`, releases a channel build. The action checks out `github.event.workflow_run.head_sha` for it, so a `workflow_run` caller builds the commit that CI tested. It fails unless that run was a push to this repository. A `workflow_run` caller can release nothing but a channel build. Your job owns the concurrency group.
- The action checks out the [`commit` input](release.md#release-an-earlier-commit) itself, so your job does not have to. Your own steps before the action run before it checks the commit. A refused commit stays checked out with the checkout credentials, so do not run its code in later steps with `if: always()` or `if: failure()`.
- `failure-command` only sees failures inside the action, not in your own steps.

For [already-reviewed source and package collections](../workflow/reviewed_ruby_gem.md), configure `Workflow::ReviewedRubyGem` in the Rakefile. `prepare-artifacts-command` runs after Ruby setup, before the release tasks load, to prepare explicit input archives. `artifacts` adds paths to preserve, one per line. Both default to empty and must use reviewed inputs.

## Trusted Publishing

Register a RubyGems trusted publisher with your repository, your workflow filename (`release.yml` above), and environment `release`. Leave the Workflow Repository fields blank. For an existing gem, [`release:trust:add`](../trusted_publishing.md) can register it.

For first publication, pass the numeric account ID from the pending trusted publisher as `rubygems-owner`; omit it later. Logging in works as with the [reusable workflow](release.md#permissions-and-authentication). To require approval from a maintainer, see [Maintainer-Approved Publication](../../RELEASING.md#maintainer-approved-publication).

To check the setup, set `dry-run: 'true'` for a [dry run](release.md#dry-run). Run it from the same workflow file and `release` environment, since RubyGems matches both.

## Permissions

Add the [permissions](release.md#permissions-and-authentication) each feature needs to your job. For [container images](../containers.md) on registries other than `ghcr.io`, set the login variables in the job's `env:`, so every step of the action sees them.

## Release and Recovery

Release as in [Make a Release](../../README.md#4-make-a-release). See [Verify and Recover](../../RELEASING.md#verify-and-recover).
