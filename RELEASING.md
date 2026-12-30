# Releasing

These instructions do not authorize publication. Upgrade the gem and the pinned workflow or action together; see [UPGRADING.md](UPGRADING.md).

## One-Time Setup

1. Add a caller workflow, create the `release` environment, and configure a RubyGems trusted publisher, as described in [README Usage](README.md#usage).
2. Protect the environment as described in [Maintainer-Approved Publication](#maintainer-approved-publication).
3. Allow the Actions token to push fast-forward commits and tags.

A branch rule that requires PRs blocks the Actions token. A bypass for a separate release App keeps PR enforcement. A [release through a pull request](docs/workflow/ruby_gem.md#releases-through-pull-requests) and a [tag-only release](docs/workflow/ruby_gem.md#tag-only-releases) need no push to the branch. Pushes by the Actions token do not trigger other push workflows, so the release run must run every check you need.

This repository lets all writers push directly but blocks force pushes and deletion. Ordinary development still uses PRs. For this project's own trusted publisher, leave the workflow repository fields blank: `publish.yml` starts the run, but the OIDC job runs in this repository's `release.yml`.

### Maintainer-Approved Publication

An environment alone does not restrict publication. Under **Settings > Environments > release**, configure [environment protection](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments):

- **Required reviewers:** Select maintainers; any one can approve.
- **Prevent self-review:** Enable to require a second person; disable to let a maintainer approve their own dispatch.
- **Administrator bypass:** Disable if approval must always be required.
- **Deployment branches and tags:** Allow only the default branch (`master` here), with no tag rules.

Availability depends on visibility and plan, so confirm these controls exist. Any writer can still dispatch, but the job waits for approval before it runs or gets credentials. Environments cannot limit who dispatches. Reviewers of `release` approve dry runs and channel builds too. To hold only releases, [use another environment](docs/actions/release.md#require-approval-for-a-release) for them.

## Prepare and Publish

Releases run from the default branch with a clean checkout. See [Execution](docs/actions/release.md#execution) for the checks and step order.

Test and build before you authorize a release:

```sh
bundle exec rake
bundle exec rake build
```

### Releasing This Project

The manual **Release** workflow is [`.github/workflows/publish.yml`](.github/workflows/publish.yml). The [self-release walkthrough](examples/self_release/README.md) explains its configuration. Merges and schedules never publish.

1. Check the trusted publisher with a [dry run](docs/actions/release.md#dry-run), which releases nothing: `gh workflow run publish.yml --ref master -f dry-run=true`.
2. Only with explicit authorization, passing validation, and confirmed setup, dispatch the release. A required reviewer then approves the `release` environment.

```sh
gh workflow run publish.yml --ref master
```

Every dispatch tries to publish. With nothing to release, validation fails, or preparation fails when [GitHub release notes](docs/changelogs.md#github-release-notes) are empty. The `RUBYGEMS_OWNER_ID` repository variable, when set, is passed as `rubygems-owner`. It is an account ID, not an API key, and only pending publishers need it.

### Releasing a Consumer Project

Follow [Make a Release](README.md#4-make-a-release). Never run publication as a preview; use a [dry run](docs/actions/release.md#dry-run). Custom commands run with release privileges, must be trusted, and must keep the [documented order and guards](docs/usage.md#custom-callbacks). Callers that skip `release:publish` handle [authentication](docs/actions/release.md#permissions-and-authentication) themselves.

## Publish the Action to Marketplace

Marketplace listing is manual and separate from the release.

1. Confirm the new tag contains root `action.yml` and matches the gem and GitHub Release. Never move a tag to add metadata.
2. Make sure the owner has accepted the Marketplace Developer Agreement.
3. Edit the GitHub Release, select **Publish this Action to the GitHub Marketplace**, choose categories, and save.

See [GitHub's requirements](https://docs.github.com/en/actions/how-tos/create-and-publish-actions/publish-in-github-marketplace).

## Verify and Recover

Check the RubyGems version, the tag commit, the GitHub Release with its gem and any [release assets](docs/assets.md), and the next development commit if enabled. Never overwrite a published version or move a release tag. Only opt-in [floating tags](docs/workflow/ruby_gem.md#floating-tags) move.

To recover, rerun with the same source commit and inputs, including the release date. A new run of a tag-only release or a channel build can take the source commit as its [`commit` input](docs/actions/release.md#release-an-earlier-commit) after the branch moved. A rerun finishes only what is missing. A new run never picks up an older unfinished release. Rerun a failed release before you make a new one: when a higher version was released since and the tag of the failed one is missing, the rerun is refused. Then create the tag and the GitHub Release by hand from the [recovery artifacts](docs/actions/release.md#default-branch-advanced-during-publication). See [Recovery and Reruns](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#recovery-and-reruns).

On a rerun:

- **Build** must produce the same gem. Keep toolchains, gemspecs, generated files, and signing inputs stable. Capture sets `SOURCE_DATE_EPOCH` to the committer time of the source commit, which sets the gemspec date and archive timestamps.
- **RubyGems** accepts an existing version only if its SHA-256 matches. If the release warns that RubyGems does not show the version yet, wait and check it; do not publish again.
- **Git** reuses matching commits, never moves tags, and never rewinds newer remote commits.
- **Floating tags** that are behind move forward. None move back.
- **Bump** calculates from the release version, so it never bumps twice.
- **Channels:** a run for a source commit that already has a [channel](docs/workflow/ruby_gem.md#prerelease-channels) tag finishes that build, even after a newer stable release. A rerun also finishes removing old builds of a channel with `keep:`.
- **Downloads** are reused within an attempt and run again in a new one. Re-running only the failed job keeps the earlier jobs' artifacts, so the bytes match. Re-running all jobs rebuilds them, so a gem, prebuilt archive, or asset built from them must be reproducible, or RubyGems, the reviewed digest, or the hosted asset check stops the release. A rerun of a published release downloads again, so its artifacts must not have expired.
- **Release assets** are built again on a new runner. A hosted asset with the same SHA-256 is kept, and a differing one stops the run. Make the package command reproducible, for example with `SOURCE_DATE_EPOCH`; otherwise delete the differing hosted asset by hand before rerunning.
- **Container registries** get only what they lack. A version tag that holds the same images is kept, and one that holds others fails. Once any [registry](docs/containers.md) holds the version, do not delete its asset from the GitHub Release to force a rebuild.
- **GitHub Release** corrects a differing title and wrong prerelease or latest flags, and uploads missing files. It keeps the notes of an existing release, even if a person edited them. A hosted gem with the same SHA-256 is kept, and a differing one stops the run. Then rerun with the RubyGems version that built the hosted file, or, if nobody uses that file, delete it by hand and rerun. Creation is tried up to six times, five seconds apart, while GitHub does not see the pushed tag yet. With [`GitHubReleaseNotes`](docs/changelogs.md#github-release-notes), a rerun reads the notes from the pushed release tag.

Custom commands and callbacks must be idempotent too. Reruns verify the gem, Git, hosting, and bump, not your callbacks. Notifications need a receiver-side check or a stable key such as `"release/example/1.2.3/success"`, never a run ID; otherwise they may be sent twice.

Before publishing, the workflow uploads [recovery artifacts](docs/actions/release.md#recovery-artifacts) for manual inspection. Nothing restores them. Investigate conflicting checksums or tags and unexpected branch changes. If the default branch moved during publication, follow [the manual recovery](docs/actions/release.md#default-branch-advanced-during-publication).
