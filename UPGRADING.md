# Upgrading

Upgrade the gem and pinned workflow or action together. Apply the relevant changes below; see the linked PRs for details.

## Upgrading To 0.13.0

### Container Images Are Attested

With `attestations: build-provenance` and `containers:`, a stable release now also attests each container image ([#140](https://github.com/dblock/ruby-gem-release/pull/140)). There is nothing to change. The digest that `gh attestation verify oci://` looks up is that of the index in the registry.

### A Missing Attestation Stops the Release

The `publish` of the built-in workflows now fails when `INPUT_ATTESTATIONS` names a kind that `RELEASE_ATTESTATIONS` does not. The action and the reusable workflow set both. If your own workflow sets `INPUT_ATTESTATIONS`, set `RELEASE_ATTESTATIONS` for the publish step once `actions/attest` returned an attestation ID.

### The Gem Depends on `bundler-sbom`

`bundle install` now also installs `bundler-sbom`, `rexml`, and `spdx-licenses`, which [generate an SBOM](docs/assets.md#generated-sbom) ([#143](https://github.com/dblock/ruby-gem-release/pull/143)). If your Gemfile has `bundler-sbom` at another version than 0.4.0, change it to 0.4.0 or remove it. If you commit `Gemfile.lock`, it lists the three gems after the upgrade.

### Only Channel Builds Start After CI

A run started by `workflow_run` can now only build a declared [prerelease channel](docs/workflow/ruby_gem.md#prerelease-channels) ([#164](https://github.com/dblock/ruby-gem-release/pull/164)). Before, any other version, or none, released the newest commit of the default branch, which CI may not have tested. Start other releases with `workflow_dispatch`.

## Upgrading To 0.12.0

### Rename to the Shared Names

Inputs, keywords, classes, hook stages, and variables now have the [names that the Releases as Code libraries share](https://github.com/dblock/releases-as-code/blob/master/design/names.md) ([#129](https://github.com/dblock/ruby-gem-release/pull/129)). The old names no longer work. Behavior is the same.

#### Workflow and Action Inputs

| Old                 | New                                             |
| ---                 | ---                                             |
| `system-setup`      | `system-setup-command` (reusable workflow only) |
| `prepare-artifacts` | `prepare-artifacts-command`                     |
| `validate`          | `validate-command`                              |
| `prepare`           | `prepare-command`                               |
| `test`              | `test-command`                                  |
| `publish`           | `publish-command`                               |
| `bump`              | `bump-command`                                  |
| `success`           | `success-command`                               |
| `failure`           | `failure-command`                               |

The default `git-user-email` is now `41898282+github-actions[bot]@users.noreply.github.com`.

#### Keywords and Values

| Old                                        | New                                            |
| ---                                        | ---                                            |
| `destination:`                             | `publisher:`                                   |
| `hosting:`                                 | `host:`                                        |
| `Channel.new(publish:)`                    | `Channel.new(destinations:)`                   |
| `:hosting`                                 | `:github`                                      |
| `:destination`                             | `:rubygems`                                    |
| `Workflow::Preflight.new(publish:)`        | `Workflow::Preflight.new(destinations:)`       |
| `Channel#publish`, `Channel#publish?`      | `Channel#destinations`, `Channel#destination?` |
| `Channel::PUBLISH`                         | `Channel::DESTINATIONS`                        |
| `verification_delay:`                      | `verification_delay_seconds:`                  |
| `workflow.destination`, `workflow.hosting` | `workflow.publisher`, `workflow.host`          |

#### Classes

| Old                      | New                           |
| ---                      | ---                           |
| `Destination`            | `Publisher`                   |
| `Destination::RubyGems`  | `Publisher::RubyGems`         |
| `Hosting::GitHubRelease` | `ReleaseHost::GitHub`         |
| `Download::URL`          | `Download::Url`               |
| `Workflow::Hooks`        | `Workflow::LifecycleHooks`    |
| `ExecutionContext`       | `ReleaseHookContext`          |
| `RSpec::Destination`     | `RSpec::SimulatedRegistry`    |
| `RSpec::Hosting`         | `RSpec::SimulatedReleaseHost` |
| `RSpec::Project`         | `RSpec::ReleaseTestProject`   |

The `require` paths follow the classes, such as `ruby-gem-release/release_host/github`.

#### Hook Stages

| Old                      | New        |
| ---                      | ---        |
| `prepare_release`        | `prepare`  |
| `checkpoint`             | `preserve` |
| `commit_release`         | `commit`   |
| `build_package`          | `build`    |
| `tag_release`            | `tag`      |
| `publish_registry`       | `publish`  |
| `push_release`           | `push`     |
| `publish_hosted_release` | `host`     |
| `prepare_next`           | `next`     |

`before` and `after` raise for an old name. Code that compares `ctx.stage` or `failure.error.stage` with an old name must change too.

#### Tasks and Methods

The task and methods named after a step follow it ([#130](https://github.com/dblock/ruby-gem-release/pull/130)). Upgrade the gem and the pinned workflow or action together, because the older ones run the old task.

| Old                           | New                         |
| ---                           | ---                         |
| `release:workflow:checkpoint` | `release:workflow:preserve` |
| `workflow.checkpoint!`        | `workflow.preserve!`        |
| `changelog.prepare_next!`     | `changelog.next!`           |

A custom `changelog:` object must rename its method. A changelog that still has `prepare_next!` fails after publication, when the release prepares the next development version.

#### Actions Step IDs

`failure.phase`, `ctx.step.id`, and `ctx.steps` use the new IDs.

| Old                                  | New                |
| ---                                  | ---                |
| `capture_release_context`            | `capture`          |
| `validate_release`                   | `validate`         |
| `prepare_release`                    | `prepare`          |
| `resolve_prepared_version`           | `resolve_version`  |
| `checkpoint_release`                 | `preserve`         |
| `preserve_release_artifacts`         | `upload_artifacts` |
| `publish_release`                    | `publish`          |
| `prepare_next_development_iteration` | `next`             |
| `release_success_callback`           | `success`          |
| `release_failure_callback`           | `failure`          |

Outside Actions, `failure.phase` holds a task name, so it can be `release:workflow:preserve`. The other step IDs are the same.

#### Validation After Edits

`validate-command`, `validate:`, and the `validate` hooks now run after `release:prepare`, not before it ([#133](https://github.com/dblock/ruby-gem-release/pull/133)). They see the new version and changelog, and must not change files. Move checks that need the old files to `before(:prepare)`. A check for pending notes alone now fails, because preparing moves the notes into the version's section, so check `released?(ctx.release.version) || pending?`. A custom `prepare` callback calls `git.stage_release!` instead of `git.stage_changes!` to restore its edits.

A failure before the release commit now restores the files that `release:prepare` edited. New files and other changes stay, and are listed. A custom workflow file needs a `release:workflow:restore` step, and a custom `git:` object needs `stage_release!` and `restore_release!` to restore.

A semantic release now analyzes commits in `release:prepare`, before its hooks, so having nothing to release fails in the `prepare` phase. Move setup that analysis needs from `before(:validate)` to `after(:capture)`.

A channel build is now compared with stable releases only, on the latest commit of its branch.

#### Prerelease Channels

A channel release now pushes its tag before it publishes the gem, so `push` hooks run before `publish`. A failed publication leaves the tag, which holds the build number, and a rerun finishes that build. `keep:` no longer deletes draft prereleases or their tags.

#### Versions, Notes, and Source Dates

- A new version must be higher than every release tagged on the current branch's history. A release that is not higher now fails before any change. Reruns of a release still work.
- With `changelog: nil`, or an `rgr.json` project that turns the changelog off or has none, the notes are `Release X.Y.Z.`. To keep GitHub's generated notes, pass `changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new`, or set `"changelog-format": "github-release-notes"`. Rerunning an older release replaces its generated notes with the new line.
- Capture always sets `SOURCE_DATE_EPOCH` to the source commit time and replaces a value that you set.

#### Asset Command Variables

| Old                       | New                   |
| ---                       | ---                   |
| `RELEASE_ASSET_DIRECTORY` | `RGR_ASSET_DIRECTORY` |
| `RELEASE_VERSION`         | `RGR_RELEASE_VERSION` |
| `RELEASE_COMMIT`          | `RGR_RELEASE_COMMIT`  |

This applies to the `package_command:` and `artifact_check_command:` of `Assets`. The `{artifact-directory}`, `{release-version}`, and `{release-commit}` placeholders are the same.

The errors that named the replacements for `bump:` and `expand_references:` are gone. These keywords now raise Ruby's unknown keyword error.

Finish or [recover](RELEASING.md#verify-and-recover) an interrupted release before you upgrade. A rerun uses the commit and the pinned workflow that the release started with.

## Upgrading To 0.11.0

### Grant `actions: read`

Before publication, both Actions interfaces now download the recovery artifact again and verify it ([#109](https://github.com/dblock/ruby-gem-release/pull/109)). This needs `actions: read`. A caller that sets `permissions:` must add it:

```yaml
permissions:
  actions: read
  contents: write
  id-token: write
```

Without it, the release fails at the verification step, before anything is published.

### Replace `bump:` and `expand_references:`

Two true/false keywords now take values ([#118](https://github.com/dblock/ruby-gem-release/pull/118)). The old keywords raise an error that names the replacement.

`Workflow::SemanticRubyGem` takes `next_version:` instead of `bump:`. The default, `nil`, still skips the next development version. `bump: true` becomes `next_version: :patch`, or `:minor` or `:major` to bump that part:

```ruby
RubyGemRelease::Workflow::SemanticRubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  next_version: :patch
).install_tasks
```

`Changelog::Notes` takes `references:` instead of `expand_references:`. The default, `:keep`, keeps reference links as written. `expand_references: true` becomes `references: :inline`.

### Other Changes

Nothing else needs changes. [#104](https://github.com/dblock/ruby-gem-release/pull/104) adds [`Changelog::GitHubReleaseNotes`](docs/changelogs.md#github-release-notes), and both Actions interfaces now pass `GH_TOKEN` to the preparation step.

To replace a handwritten changelog with GitHub's generated notes, pass the new changelog:

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new
).install_tasks
```

Any existing changelog file is then left untouched. Preparation calls GitHub and needs full history and the token, which the Actions interfaces already provide.

The release state file has a new `release_notes` field, and execution contexts gain `release_notes` and `record_release_notes!`. `Tasks` now passes `release_notes:` to `provider.context`, so a custom `ExecutionContext` subclass that lists its keyword arguments must also accept `release_notes:`, or accept `**` and pass it to `super`.

## Upgrading To 0.7.0

### Version Objects Require `set!`

Custom version objects passed to `Workflow::RubyGem`, `Workflow::SemanticRubyGem`, or `Version::References` must implement `read`, `set!(value)`, and `increment!(from:)`; construction raises `ArgumentError` naming any missing method ([#76](https://github.com/dblock/ruby-gem-release/pull/76)). Previously `set!` was required only when selecting an explicit release version. Add a `set!` that writes and returns the supplied version:

```ruby
def set!(value)
  File.write(@path, value)
  value
end
```

Built-in `RubyConstant` and `PlainText` already implement it.

### Optional Commonmarker

Commonmarker is now optional rather than a runtime dependency. Projects using built-in Markdown changelogs must explicitly add `gem 'commonmarker', '~> 2.10'` to their development Gemfile. Core packaging, registry publication, hosting, and custom callbacks install without native dependencies, including on JRuby. Markdown operations fail with an installation hint when Commonmarker is unavailable; they never fall back to less accurate section parsing.

## Upgrading To 0.5.1

Additive [lifecycle hooks](docs/workflow/hooks.md) are available on both workflows without replacing existing callbacks. Existing success/failure callbacks and explicit replacement interfaces remain supported. Preparation hooks run inside trusted Git staging; publication order and build behavior are unchanged.

## Upgrading To 0.5.0

From 0.4.x, update both the gem and pinned Actions reference. Install only one workflow or manual task configuration.

### Callback and Command Changes

Before, inside `Tasks.install`:

```ruby
tasks.before_release { |release| puts release.version }
tasks.after_release { |release| puts release.version }
```

After:

```ruby
tasks.prepare { |ctx| puts ctx.release.version }
tasks.bump { |ctx| puts ctx.release.version }
```

Rename explicit Rake commands to `release:prepare` and `release:bump`; there are no aliases ([#30](https://github.com/dblock/ruby-gem-release/pull/30)). Real bump callbacks must still edit, commit, and push, then call `ctx.record_next_version!`. For complete wiring, use the [manual callback example](docs/usage.md#custom-callbacks).

Prepared-release test overrides change from:

```yaml
with:
  validate: bundle exec rake spec
```

To:

```yaml
with:
  test: bundle exec rake spec
```

`validate` checks preconditions before edits and fails when there is nothing to release. Custom commands must exit nonzero on invalid state; decision outputs are no longer read, and the `skipped` interface output is removed. Ruby callbacks raise on failure; normal completion, including `nil`, succeeds, while returning `false` also fails. Upgrade the gem and pinned interface together.

### Environment and Release Value Names

Update custom commands and provider environment hashes to use these names; there are no aliases ([#42](https://github.com/dblock/ruby-gem-release/pull/42)). Public workflow and action inputs such as `gemspec` and `rubygems-owner` are unchanged, as are standard GitHub, RubyGems, and reproducible-build variables.

| Previous name              | Replacement              |
| ---                        | ---                      |
| `INPUT_GEMSPEC`            | `INPUT_GEMSPEC_PATH`     |
| `GEMSPEC`                  | `GEMSPEC_PATH`           |
| `RELEASE_PREVIOUS_VERSION` | `GEMSPEC_VERSION`        |
| `RELEASE_INITIAL_COMMIT`   | `SOURCE_COMMIT`          |
| `RELEASE_REF`              | `SOURCE_REF`             |
| `RELEASE_DIRECTORY`        | `RELEASE_DATA_DIR`       |
| `RELEASE_STATE`            | `RELEASE_STATE_FILE`     |
| `RELEASE_AUTHENTICATION`   | `RELEASE_AUTH_MODE`      |
| `RELEASE_STEPS`            | `RELEASE_STEPS_JSON`     |
| `RELEASE_FAILURE_PHASE`    | `RELEASE_FAILED_STEP_ID` |
| `COMMAND`                  | `RELEASE_COMMAND`        |
| `RUBYGEMS_OWNER`           | `RUBYGEMS_OWNER_ID`      |

Rename `release.previous_version` to `release.gemspec_version` and the `Release.new` keyword `previous_version:` to `gemspec_version:`. The gemspec version is captured before release preparation, not the last published version; the source commit is the checkout commit hash captured at workflow start, not necessarily the later tagged commit. See [release values](docs/release.md).

### Component Changes

- Remove GitHub step `outputs` and `Package::RubyGem#name`; step history exposes only `id`, `outcome`, and `conclusion`, and package identity comes from the verified archive. Call `Git#check_current!` without a positional release argument ([#47](https://github.com/dblock/ruby-gem-release/pull/47)).
- Remove the `schema_version` field from invocation-local state files ([#45](https://github.com/dblock/ruby-gem-release/pull/45)). Only `analysis` and `next_version` are accepted; unexpected fields and malformed values still fail. Capture creates fresh private files, so no migration is needed.
- Remove `ExecutionProvider#output` and `#outputs`, `Git#check_tag!` and `#published?`, `Destination#check_version!`, and `GitHubRelease#published?` ([#43](https://github.com/dblock/ruby-gem-release/pull/43)). Providers transport environment exports. Registry destinations retain checksum-verified `published?`, while Git and hosting reconcile within their operations. Capture creates fresh invocation-local state files; do not reuse older formats.
- Capture defaults `SOURCE_DATE_EPOCH` to the committer timestamp of the original source commit, controlling the gemspec date and archive timestamps. Explicit values take precedence. Reruns must use the same source commit and build inputs; use the original epoch when reproducing older packages. See [package builds](docs/packages.md#methods) and [#40](https://github.com/dblock/ruby-gem-release/pull/40).
- Release tasks must be idempotent for the same checkout and inputs, without recovery flags or state restoration. Actions configurations need a `workflow:` implementing `checkpoint!` before artifact preservation. Destinations need checksum-verified `published?(release, package:)`; version objects must accept `increment!(from:)` to anchor bumps to the release version, and default validation needs changelog `released?(version)` or a custom callback. Hosted metadata/assets are replaceable; Git tags and registry versions remain immutable. See [reruns](RELEASING.md#verify-and-recover) and [#40](https://github.com/dblock/ruby-gem-release/pull/40).
- Authentication is now part of `release:publish`, through the destination's `authenticate!(provider:)` hook; subclass `Destination` for its default that retains preconfigured credentials, or implement the hook on custom destination objects. RubyGems exchanges accept an optional owner and export credentials without creating or modifying `~/.gem/credentials`. Custom commands bypassing `release:publish` must own authentication; callbacks invoked by the task inherit its exported key variables. Authentication failures are reported under `publish_release`, not a separate authentication step. See [#36](https://github.com/dblock/ruby-gem-release/pull/36).
- Git and package objects now use `RELEASE_DATA_DIR` instead of `RUNNER_TEMP`; direct Git identity defaults are provider-neutral. Standard Actions behavior is unchanged. Inject `provider:` to replace execution services independently of hosting and registry destinations. See [#32](https://github.com/dblock/ruby-gem-release/pull/32).
- Move package publication to `Destination::RubyGems` using `publish!(release, package:)`. Configure `destination:` on the standard workflow, or pass `package:` and `destination:` to manual `Tasks.install`. See [#31](https://github.com/dblock/ruby-gem-release/pull/31).
- Callback arguments are now execution contexts: replace `release.version` with `ctx.release.version`, and `failure.release` with `failure.context.release`. Use `ctx.step`, `steps`, `workflow`, and `run` for execution metadata; custom bump callbacks must call `ctx.record_next_version!` to propagate their next version. Rename `Workflow::Context` to `Workflow::Environment`. See [#31](https://github.com/dblock/ruby-gem-release/pull/31).
- Local callbacks receive `ExecutionContext` with a logical task ID and `run: nil`; GitHub Actions callbacks receive its `ExecutionContext::GitHub` subclass with Actions history and run metadata. See [#31](https://github.com/dblock/ruby-gem-release/pull/31).
- Empty pending notes and no releasable semantic commits now fail validation and invoke failure handling, replacing the successful skipping introduced in [#29](https://github.com/dblock/ruby-gem-release/pull/29). See [#40](https://github.com/dblock/ruby-gem-release/pull/40).

## Upgrading To 0.4.0

- The `version` input now selects the release version rather than only asserting it. Replace `RubyConstant#set` with `set!`; custom version objects and preparation commands must honor the selection. See [#26](https://github.com/dblock/ruby-gem-release/pull/26).
- Both built-in changelog formats reject empty notes on `release!`. Add actual notes; placeholders and structural Markdown do not count. See [#24](https://github.com/dblock/ruby-gem-release/pull/24).
- Already published RubyGems versions and version-lookup failures stop the release. Recover partial publication instead of blindly retrying. See [#25](https://github.com/dblock/ruby-gem-release/pull/25).

## Upgrading To 0.3.1

Keep the checkout clean after dependency setup; remove or intentionally ignore generated artifacts. Wrap custom preparation and next development iteration edits in `git.stage_changes!`. Publication rejects unrelated working-tree or index changes instead of staging them. See [#23](https://github.com/dblock/ruby-gem-release/pull/23).

## Upgrading To 0.3.0

Set `timezone` explicitly if you need a timezone other than the `UTC` default for release dates and Git timestamps. Use an installed named timezone such as `America/New_York`. See [#22](https://github.com/dblock/ruby-gem-release/pull/22).

## Upgrading To 0.2.3

Remove `dry-run` inputs, `dry_run` constructor arguments, and `release.dry_run?` checks. Dispatching requests real publication, not a preview; test and build locally first. See [#21](https://github.com/dblock/ruby-gem-release/pull/21).

## Earlier Interfaces

Replace the former `github-release` command input with `publish`, which controls the entire publication sequence. To disable only hosted releases, set `hosting: nil` rather than disabling publication.
