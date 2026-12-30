# Changelog

## 0.13.0 (Next)

- [#140](https://github.com/dblock/ruby-gem-release/pull/140): Attest container images by their index digest with `attestations: build-provenance`, before anything is published. Publication fails if a requested attestation was not made - [@dblock](https://github.com/dblock).
- [#141](https://github.com/dblock/ruby-gem-release/pull/141): Attach the SBOM that the build writes to the GitHub Release with `sbom`, and sign it with `attestations: sbom` - [@dblock](https://github.com/dblock).
- [#143](https://github.com/dblock/ruby-gem-release/pull/143): Generate the SBOM of a gem with `{ "sbom": { "generate": "cyclonedx" } }` in `rgr.json`, using `bundler-sbom` - [@dblock](https://github.com/dblock).
- [#144](https://github.com/dblock/ruby-gem-release/pull/144): List the features in the README, with links to the documentation of each, including the SBOM - [@dblock](https://github.com/dblock).
- [#146](https://github.com/dblock/ruby-gem-release/pull/146): Run release specs faster by starting `bundle exec rake` once for each project instead of once for each task. Call `close` if you create a `ReleaseTestProject` without `with_release_project` - [@dblock](https://github.com/dblock).
- [#147](https://github.com/dblock/ruby-gem-release/pull/147): Release without changing the branch with `branch_updates: :none`, or `branch-updates` in `rgr.json`. Only the tag is pushed - [@dblock](https://github.com/dblock).
- [#148](https://github.com/dblock/ruby-gem-release/pull/148): Release through a pull request with `branch_updates: :pull_request`, or `branch-updates` in `rgr.json`. The tag is pushed, and a pull request brings the release to the branch - [@dblock](https://github.com/dblock).
- [#150](https://github.com/dblock/ruby-gem-release/pull/150): Recommend `branch_updates: :pull_request` or `:none` when the rules of the release branch refuse a direct push. Preflight does so in its error, and `release:trust:add` does so at setup - [@dblock](https://github.com/dblock).
- [#151](https://github.com/dblock/ruby-gem-release/pull/151): With `branch_updates: :none`, build a channel on the next patch after the highest stable release when the version file has no higher version, so that file can hold a placeholder such as `0.0.0` - [@dblock](https://github.com/dblock).
- [#151](https://github.com/dblock/ruby-gem-release/pull/151): Finish an existing channel build when it runs again after a newer stable release - [@dblock](https://github.com/dblock).
- [#151](https://github.com/dblock/ruby-gem-release/pull/151): Refuse a new channel build of a commit that lacks the source commit of the highest stable release - [@dblock](https://github.com/dblock).
- [#152](https://github.com/dblock/ruby-gem-release/pull/152): Tag the source commit without any edit with `tag_updates: :none`, or `tag-updates` in `rgr.json`. The version file can hold a placeholder, and the gemspec gets the released version as `RGR_RELEASE_VERSION` - [@dblock](https://github.com/dblock).
- [#153](https://github.com/dblock/ruby-gem-release/pull/153): Generate the SBOM of a release with assets or container images too, with the operating system packages of images that use apk or dpkg - [@dblock](https://github.com/dblock).
- [#154](https://github.com/dblock/ruby-gem-release/pull/154): Add your own CycloneDX files to a generated SBOM with `include`, such as a list of npm packages in an image - [@dblock](https://github.com/dblock).
- [#155](https://github.com/dblock/ruby-gem-release/pull/155): Stop the release when a hook or a command commits, or moves `HEAD` or the release tag. The tag could then name a commit that the files were not built from - [@dblock](https://github.com/dblock).
- [#156](https://github.com/dblock/ruby-gem-release/pull/156): Accept the merged pull request of the last release after the default branch is renamed, and on a maintenance branch cut after the merge. Refuse a new release from a commit before the merge, which published the same changelog entries again - [@dblock](https://github.com/dblock).
- [#157](https://github.com/dblock/ruby-gem-release/pull/157): Keep the notes of a GitHub Release that already exists when a release runs again, even if a person edited them - [@dblock](https://github.com/dblock).
- [#158](https://github.com/dblock/ruby-gem-release/pull/158): Stop when the GitHub Release already has a gem file with different content, instead of replacing it - [@dblock](https://github.com/dblock).
- [#160](https://github.com/dblock/ruby-gem-release/pull/160): Do not require push access to the branch in the preflight of a reviewed release, which pushes nothing - [@dblock](https://github.com/dblock).
- [#161](https://github.com/dblock/ruby-gem-release/pull/161): Stop before publication when a version reference matches in a workflow file, which the token of a workflow cannot push - [@dblock](https://github.com/dblock).
- [#162](https://github.com/dblock/ruby-gem-release/pull/162): Treat the exact version of a channel build, such as `1.2.0.pre.next.3`, as a build of that channel. It was released as an ordinary prerelease, to the branch and RubyGems - [@dblock](https://github.com/dblock).
- [#164](https://github.com/dblock/ruby-gem-release/pull/164): Refuse a release after CI, started by `workflow_run`, that is not a build of a declared channel. An empty or stable version released the tip of the default branch, which CI may not have tested - [@dblock](https://github.com/dblock).
- [#166](https://github.com/dblock/ruby-gem-release/pull/166): Choose the GitHub environment of the release job with the `environment` input, for example to [require approval](docs/actions/release.md#require-approval-for-a-release) for releases but not for dry runs. `release:trust:add` accepts another `ENVIRONMENT` for the reusable workflow - [@dblock](https://github.com/dblock).
- [#167](https://github.com/dblock/ruby-gem-release/pull/167): Release an [earlier commit](docs/actions/release.md#release-an-earlier-commit) of the dispatched branch with the `commit` input, for a tag-only release or a channel build - [@dblock](https://github.com/dblock).
- Your contribution here.

## 0.12.0 (2026/12/22)

- [#119](https://github.com/dblock/ruby-gem-release/pull/119): Publish `docker save` release assets to container registries with `containers:` and `RubyGemRelease::ContainerTarget`, without Docker in the release job. The GitHub token logs in only to `ghcr.io`, and other registries need `auth: :variables` - [@dblock](https://github.com/dblock).
- [#120](https://github.com/dblock/ruby-gem-release/pull/120): Give the README the same layout as the other Releases as Code libraries and link to them, and point agents to the conventions they share - [@dblock](https://github.com/dblock).
- [#121](https://github.com/dblock/ruby-gem-release/pull/121): Move floating Git tags, such as `v1` and `v1.2`, to each stable release with `floating_tags:` - [@dblock](https://github.com/dblock).
- [#122](https://github.com/dblock/ruby-gem-release/pull/122): Add `release:trust:add` and `release:trust:list` to set up RubyGems trusted publishers - [@dblock](https://github.com/dblock).
- [#123](https://github.com/dblock/ruby-gem-release/pull/123): Turn off the next development version with `next_version: nil` in `Workflow::RubyGem` - [@dblock](https://github.com/dblock).
- [#124](https://github.com/dblock/ruby-gem-release/pull/124): Release only to GitHub with `destinations: [:github]`. `destinations:` takes `:github` and `:rubygems`, on stable releases and prerelease channels - [@dblock](https://github.com/dblock).
- [#125](https://github.com/dblock/ruby-gem-release/pull/125): Build and test the release in a dry run, without pushing or publishing it, and add a `dry-run` input to the action. Custom `prepare-artifacts-command`, `validate-command`, `prepare-command`, and `test-command` commands now run in dry runs - [@dblock](https://github.com/dblock).
- [#126](https://github.com/dblock/ruby-gem-release/pull/126): Keep release settings in an optional `rgr.json`, loaded with `RubyGemRelease::Configuration` - [@dblock](https://github.com/dblock).
- [#128](https://github.com/dblock/ruby-gem-release/pull/128): Simplify the documentation, merge the small reference pages, and link to the Releases as Code design for shared behavior - [@dblock](https://github.com/dblock).
- [#129](https://github.com/dblock/ruby-gem-release/pull/129): Rename inputs, keywords, classes, hook stages, and asset command variables to the names that the Releases as Code libraries share. This breaks existing callers. See [Upgrading](UPGRADING.md#upgrading-to-0120) - [@dblock](https://github.com/dblock).
- [#130](https://github.com/dblock/ruby-gem-release/pull/130): Name the Actions step IDs, the `release:workflow:preserve` task, `preserve!`, `next!`, and `floating_tags!` after the shared hook steps. This breaks existing callers. See [Upgrading](UPGRADING.md#tasks-and-methods) - [@dblock](https://github.com/dblock).
- [#131](https://github.com/dblock/ruby-gem-release/pull/131): Push a channel tag before publishing the gem, keep draft prereleases with `keep:`, require a version higher than the branch's releases, use `Release X.Y.Z.` notes with `changelog: nil`, and always set `SOURCE_DATE_EPOCH` to the source commit time - [@dblock](https://github.com/dblock).
- [#133](https://github.com/dblock/ruby-gem-release/pull/133): Run validation after the version and changelog edits, restore the edited files when a release fails before its commit, and compare channel builds with stable releases only - [@dblock](https://github.com/dblock).
- [#135](https://github.com/dblock/ruby-gem-release/pull/135): Build a channel after CI from a listed maintenance branch, using the branch that the `workflow_run` tested instead of the default branch - [@dblock](https://github.com/dblock).
- [#136](https://github.com/dblock/ruby-gem-release/pull/136): Cancel superseded pull request checks in CI - [@dblock](https://github.com/dblock).
- [#138](https://github.com/dblock/ruby-gem-release/pull/138): Retry GitHub Release creation while GitHub does not see the pushed tag, and let a rerun from the source commit pass the push access check once the release commit is pushed - [@dblock](https://github.com/dblock).
- [#139](https://github.com/dblock/ruby-gem-release/pull/139): Retry reading the uploaded recovery artifact while GitHub does not show it yet, instead of failing the release - [@dblock](https://github.com/dblock).

## 0.11.0 (2026/12/19)

- [#104](https://github.com/dblock/ruby-gem-release/pull/104): Add `Changelog::GitHubReleaseNotes`, which publishes GitHub's generated notes from merged pull requests instead of a changelog file, generated once during preparation and reused by every later step of the release - [@dblock](https://github.com/dblock).
- [#105](https://github.com/dblock/ruby-gem-release/pull/105): Attach project-built files and a SHA-256 inventory to the GitHub Release with `assets:` and `RubyGemRelease::Assets` - [@dblock](https://github.com/dblock).
- [#106](https://github.com/dblock/ruby-gem-release/pull/106): Download artifacts of the current run, release assets, and pinned HTTPS files before the build with `download:` and the `RubyGemRelease::Download::Artifact`, `Download::ReleaseAsset`, and `Download::URL` entries - [@dblock](https://github.com/dblock).
- [#108](https://github.com/dblock/ruby-gem-release/pull/108): Add `runs-on`, `container`, and `system-setup` inputs to the reusable workflow to release on a pinned runner or in a container - [@dblock](https://github.com/dblock).
- [#109](https://github.com/dblock/ruby-gem-release/pull/109): Download the recovery artifact again through the GitHub REST API and verify its run, attempt, digest, and bytes before publication; callers need `actions: read` - [@dblock](https://github.com/dblock).
- [#110](https://github.com/dblock/ruby-gem-release/pull/110): Check last that RubyGems shows the published gem, with `verification_attempts:` and `verification_delay:` on `Destination::RubyGems`, and warn instead of failing when it is still not visible - [@dblock](https://github.com/dblock).
- [#111](https://github.com/dblock/ruby-gem-release/pull/111): Keep generated release notes in the message of an annotated release tag, so reruns reuse them instead of generating them again - [@dblock](https://github.com/dblock).
- [#112](https://github.com/dblock/ruby-gem-release/pull/112): Add `version_references:` and `release_references:` to the workflows, which update version references in other files when releasing and bumping, and fail when a pattern matches nothing - [@dblock](https://github.com/dblock).
- [#113](https://github.com/dblock/ruby-gem-release/pull/113): Attest build provenance for the gems, release assets, and inventory before publication with `attestations: build-provenance`, which needs `attestations: write` - [@dblock](https://github.com/dblock).
- [#114](https://github.com/dblock/ruby-gem-release/pull/114): Release RubyGems prereleases such as `1.2.0.rc1` with the standard and reviewed workflows, marked as GitHub prereleases - [@dblock](https://github.com/dblock).
- [#115](https://github.com/dblock/ruby-gem-release/pull/115): Release a prerelease from each passing build to a channel, such as `next`, declared with `channels:` and selected by the `version` input - [@dblock](https://github.com/dblock).
- [#116](https://github.com/dblock/ruby-gem-release/pull/116): Keep only the newest GitHub Releases of a prerelease channel with `Channel.new(keep:)` - [@dblock](https://github.com/dblock).
- [#117](https://github.com/dblock/ruby-gem-release/pull/117): Record in AGENTS.md that public parameters take values, not true/false switches - [@dblock](https://github.com/dblock).
- [#118](https://github.com/dblock/ruby-gem-release/pull/118): **Breaking:** Replace `bump:` with `next_version:` on `Workflow::SemanticRubyGem` and `expand_references:` with `references:` on `Changelog::Notes`. See [UPGRADING.md](UPGRADING.md) - [@dblock](https://github.com/dblock).

## 0.10.0 (2026/12/16)

- [#90](https://github.com/dblock/ruby-gem-release/pull/90): Publish the released changelog section as GitHub Release notes in the standard workflow instead of generated notes, read before any publication - [@dblock](https://github.com/dblock).
- [#91](https://github.com/dblock/ruby-gem-release/pull/91): Accept an Intridea Next section with release notes but no contribution placeholder, rejecting a placeholder marked differently from the configured one - [@dblock](https://github.com/dblock).
- [#92](https://github.com/dblock/ruby-gem-release/pull/92): Document manual recovery from the preserved bundle when the default branch advances during publication - [@dblock](https://github.com/dblock).
- [#93](https://github.com/dblock/ruby-gem-release/pull/93): Document disabling the local Bundler `release` tasks so the workflow is the only release path - [@dblock](https://github.com/dblock).
- [#95](https://github.com/dblock/ruby-gem-release/pull/95): Rewrite the documentation in plain language, consolidating repeated rules so each lives in one place - [@dblock](https://github.com/dblock).
- [#97](https://github.com/dblock/ruby-gem-release/pull/97): Name the `.gitignore` lines to add when Ruby setup output such as `vendor/bundle` fails the clean-checkout check, including in dry runs, and document them - [@dblock](https://github.com/dblock).
- [#98](https://github.com/dblock/ruby-gem-release/pull/98): Document installing release tasks from a separate release Gemfile with `Gem.loaded_specs` instead of `rescue LoadError` - [@dblock](https://github.com/dblock).
- [#103](https://github.com/dblock/ruby-gem-release/pull/103): Release patches from maintenance branches with the standard workflow by listing them in `branches:` on `Workflow::RubyGem`; the release commit, tag, and next version stay on that branch, and its GitHub Release is not marked latest - [@dblock](https://github.com/dblock).

## 0.9.0 (2026/11/20)

- [#89](https://github.com/dblock/ruby-gem-release/pull/89): Add a `gemfile` input to the reusable workflow and composite action that selects the Gemfile every release step installs and runs in, so release-only gems can stay out of a project's main bundle - [@dblock](https://github.com/dblock).

## 0.8.0 (2026/11/20)

- [#79](https://github.com/dblock/ruby-gem-release/pull/79): Select the next development version part with `next_version: :minor` or `:major` on `Workflow::RubyGem` and `Workflow::SemanticRubyGem` - [@dblock](https://github.com/dblock).
- [#80](https://github.com/dblock/ruby-gem-release/pull/80): Skip posting empty Danger report comments - [@dblock](https://github.com/dblock).
- [#82](https://github.com/dblock/ruby-gem-release/pull/82): Create the default package and Git temporary directories only when release data is first used, so loading a workflow leaves none behind - [@dblock](https://github.com/dblock).
- [#83](https://github.com/dblock/ruby-gem-release/pull/83): Name Intridea subsections with `sections:`, dropping sections without notes from a release and starting every Next section with all of them - [@dblock](https://github.com/dblock).
- [#85](https://github.com/dblock/ruby-gem-release/pull/85): Verify RubyGems Trusted Publishing before every release with a `release:workflow:preflight` task, add a `dry-run` workflow input that runs only that check, and name the token claims in rejected exchanges - [@dblock](https://github.com/dblock).
- [#86](https://github.com/dblock/ruby-gem-release/pull/86): Check that the release token can push to the default branch and that no repository rules would reject the release commit or tag before every release - [@dblock](https://github.com/dblock).
- [#88](https://github.com/dblock/ruby-gem-release/pull/88): Pin every action used by the reusable workflow, the composite action, and this repository's workflows to a commit SHA, with Dependabot proposing updates - [@dblock](https://github.com/dblock).

## 0.7.0 (2026/11/20)

- [#58](https://github.com/dblock/ruby-gem-release/pull/58): Replace the ruby rocket logo with a faceted ruby and upward release arrow - [@dblock](https://github.com/dblock).
- [#60](https://github.com/dblock/ruby-gem-release/pull/60): Preserve gem platform identity in archive filenames and manifests and verify RubyGems publications per platform - [@dblock](https://github.com/dblock).
- [#61](https://github.com/dblock/ruby-gem-release/pull/61): Control GitHub's latest-release selection during creation and idempotent metadata updates - [@dblock](https://github.com/dblock).
- [#62](https://github.com/dblock/ruby-gem-release/pull/62): **Breaking:** Make the native Markdown parser optional for portable core installation; Markdown users must explicitly add Commonmarker - [@dblock](https://github.com/dblock).
- [#63](https://github.com/dblock/ruby-gem-release/pull/63): Extract reviewed release notes with configurable headings and reference-link expansion - [@dblock](https://github.com/dblock).
- [#65](https://github.com/dblock/ruby-gem-release/pull/65): Audit exact archive file lists and Git source bytes with explicit generated-file exceptions - [@dblock](https://github.com/dblock).
- [#66](https://github.com/dblock/ruby-gem-release/pull/66): Publish explicit package collections and checksum-verified prebuilt archives with all-member preflight - [@dblock](https://github.com/dblock).
- [#67](https://github.com/dblock/ruby-gem-release/pull/67): Publish signed, already-reviewed source on explicit branches without editing files, creating tags, pushing Git refs, or bumping versions - [@dblock](https://github.com/dblock).
- [#68](https://github.com/dblock/ruby-gem-release/pull/68): Load prebuilt archives from original build manifests with explicit expected identities and content audits - [@dblock](https://github.com/dblock).
- [#69](https://github.com/dblock/ruby-gem-release/pull/69): Allow configuring the Intridea release date format with `date_format:`, and recognize release headings in any date format - [@numbata](https://github.com/numbata).
- [#70](https://github.com/dblock/ruby-gem-release/pull/70), [#75](https://github.com/dblock/ruby-gem-release/pull/75), [#76](https://github.com/dblock/ruby-gem-release/pull/76): Update configured version references in selected files and globs to the released version during the next development bump, wrapping Ruby constant, plain text, or custom version objects - [@dblock](https://github.com/dblock).
- [#71](https://github.com/dblock/ruby-gem-release/pull/71): Run Danger with full history, exporting reports for a separate commenting workflow so fork contributions need no write permissions - [@dblock](https://github.com/dblock).
- [#72](https://github.com/dblock/ruby-gem-release/pull/72): Support plain text version files - [@dblock](https://github.com/dblock).
- [#73](https://github.com/dblock/ruby-gem-release/pull/73): Run grouped installed-gem integration suites in parallel CI matrix jobs - [@dblock](https://github.com/dblock).
- [#76](https://github.com/dblock/ruby-gem-release/pull/76): **Breaking:** Require custom version objects to implement `read`, `set!`, and `increment!`, validated at workflow construction - [@dblock](https://github.com/dblock).
- [#77](https://github.com/dblock/ruby-gem-release/pull/77): Compose a shared lifecycle in the reviewed workflow instead of inheriting from the editing workflow; it no longer accepts `version:` or `changelog:` - [@dblock](https://github.com/dblock).
- [#78](https://github.com/dblock/ruby-gem-release/pull/78): Wrap Git in reviewed source control rather than inheriting from it, so reviewed releases cannot stage, commit, tag, or push - [@dblock](https://github.com/dblock).

## 0.6.0 (2026/11/11)

- [#50](https://github.com/dblock/ruby-gem-release/pull/50): Add optional release spec helpers, local publication adapters, and a complete example for testing project-specific release customizations in isolated repositories - [@dblock](https://github.com/dblock).
- [#51](https://github.com/dblock/ruby-gem-release/pull/51): Carry changelog subsections into the next release and remove multiple contribution placeholders - [@dblock](https://github.com/dblock).
- [#52](https://github.com/dblock/ruby-gem-release/pull/52): Support configured contribution placeholders and complete category templates in Keep a Changelog releases - [@dblock](https://github.com/dblock).
- [#53](https://github.com/dblock/ruby-gem-release/pull/53): Add Markdown section replacement and text substitution for project-specific release documentation - [@dblock](https://github.com/dblock).
- [#54](https://github.com/dblock/ruby-gem-release/pull/54): Add whole-project or selected fixture file copying to the optional release spec helper - [@dblock](https://github.com/dblock).
- [#55](https://github.com/dblock/ruby-gem-release/pull/55): Run full and integration specs concurrently while retaining isolated release processes and combined coverage - [@dblock](https://github.com/dblock).
- [#56](https://github.com/dblock/ruby-gem-release/pull/56): Configure isolated release fixtures from project workflow builders with local test adapters - [@dblock](https://github.com/dblock).
- [#57](https://github.com/dblock/ruby-gem-release/pull/57): Support relative globs and mixed file selectors when copying release spec fixtures - [@dblock](https://github.com/dblock).

## 0.5.1 (2026/11/10)

- [#49](https://github.com/dblock/ruby-gem-release/pull/49): Add ordered lifecycle hooks to standard and semantic workflows, trusted preparation hooks, structured hook failure details, a consumer customization example, and real-Git coverage - [@dblock](https://github.com/dblock).

## 0.5.0 (2026/11/10)

- [#28](https://github.com/dblock/ruby-gem-release/pull/28): Add success callbacks and structured failure callbacks with captured Ruby exceptions to both Actions interfaces - [@dblock](https://github.com/dblock).
- [#29](https://github.com/dblock/ruby-gem-release/pull/29): Add release validation callbacks and successful skipping for empty pending notes, rename the prepared-release test command input from `validate` to `test` (breaking change), and document migration in [UPGRADING.md](UPGRADING.md) - [@dblock](https://github.com/dblock).
- [#30](https://github.com/dblock/ruby-gem-release/pull/30): Rename preparation and next development iteration callbacks and Rake tasks to `prepare` and `bump`, matching the Actions command inputs (breaking change) - [@dblock](https://github.com/dblock).
- [#31](https://github.com/dblock/ruby-gem-release/pull/31): Pass provider-specific execution contexts to callbacks with step history, workflow access, run metadata, and next development version propagation; separate registry destinations from package construction with a RubyGems implementation (breaking change) - [@dblock](https://github.com/dblock).
- [#32](https://github.com/dblock/ruby-gem-release/pull/32): Separate execution-platform services into a provider-neutral base and GitHub implementation, delegate environment and failure transport, and separate identity-token acquisition from the RubyGems exchange (breaking change) - [@dblock](https://github.com/dblock).
- [#33](https://github.com/dblock/ruby-gem-release/pull/33): Verify provider-neutral releases across separate consumer processes without Actions variables, group consumer specs under `spec/integration/` with a `spec:integration` Rake task, and guide README readers from defaults to workflow extensions - [@dblock](https://github.com/dblock).
- [#35](https://github.com/dblock/ruby-gem-release/pull/35): Add self-release and GitLab semantic-release customization walkthroughs with example-local placeholder providers - [@dblock](https://github.com/dblock).
- [#36](https://github.com/dblock/ruby-gem-release/pull/36): Move authentication into publication through destination hooks, remove registry-specific YAML steps, and unify RubyGems exchanges with optional owner binding and environment-only credentials; custom publication commands must not rely on a generated credentials file (breaking change) - [@dblock](https://github.com/dblock).
- [#38](https://github.com/dblock/ruby-gem-release/pull/38): Speed up release tests by separating focused orchestration coverage from real-process consumer smoke tests and avoiding duplicate source and installed integration runs in CI - [@dblock](https://github.com/dblock).
- [#37](https://github.com/dblock/ruby-gem-release/pull/37): Add opt-in semantic releases with reachable-tag history, configurable Conventional Commits rules and versions, persisted immutable decisions, generated notes and changelog files, and optional development bumps - [@dblock](https://github.com/dblock).
- [#39](https://github.com/dblock/ruby-gem-release/pull/39): Preserve configured packages during context capture, share workflow installation and coherent state snapshots, and streamline release and migration documentation - [@dblock](https://github.com/dblock).
- [#40](https://github.com/dblock/ruby-gem-release/pull/40): Make release tasks independently idempotent with source-commit timestamps, checksum-verified publication, reusable Git refs, and replaceable hosted notes/assets; fail empty-release validation and remove the decision-output protocol (breaking change) - [@dblock](https://github.com/dblock).
- [#41](https://github.com/dblock/ruby-gem-release/pull/41): Isolate release tests from inherited release context so this project's self-release can run its test suite - [@dblock](https://github.com/dblock).
- [#42](https://github.com/dblock/ruby-gem-release/pull/42): Standardize environment names into consistent input, gemspec, source, release, and registry families, and rename `release.previous_version` and its constructor keyword to `gemspec_version` to distinguish the captured gemspec version from release history (breaking change) - [@dblock](https://github.com/dblock).
- [#43](https://github.com/dblock/ruby-gem-release/pull/43): Remove unused output-writing, strict availability, and Git/hosting readback methods and legacy state support; report failures from one coherent state snapshot (breaking change) - [@dblock](https://github.com/dblock).
- [#44](https://github.com/dblock/ruby-gem-release/pull/44): Share local commit, build, and tag preparation between artifact checkpoints and publication while preserving independent, idempotent publication - [@dblock](https://github.com/dblock).
- [#45](https://github.com/dblock/ruby-gem-release/pull/45): Remove the unused state format version and validate only invocation-local analysis and next-version fields - [@dblock](https://github.com/dblock).
- [#47](https://github.com/dblock/ruby-gem-release/pull/47): Remove obsolete step-output parsing, registry lookup instrumentation, package name access, and the unused release argument from Git branch checks; verify custom registry publication by archive identity instead of lookup counts (breaking change) - [@dblock](https://github.com/dblock).
- [#46](https://github.com/dblock/ruby-gem-release/pull/46): Correct rerun and preparation-order documentation, remove obsolete migration notes from reference pages, and keep upgrade guidance in the migration guide - [@dblock](https://github.com/dblock).
- [#48](https://github.com/dblock/ruby-gem-release/pull/48): Update this project's action and reusable workflow pins in every Markdown file under `docs/`, alongside README, to the released tag during the next development iteration - [@dblock](https://github.com/dblock).

## 0.4.0 (2026/11/08)

- [#24](https://github.com/dblock/ruby-gem-release/pull/24): Reject empty release notes in both built-in changelog formats before writing release updates, ignoring placeholders, category headings, comments, and reference definitions - [@dblock](https://github.com/dblock).
- [#25](https://github.com/dblock/ruby-gem-release/pull/25): Reject existing RubyGems versions before release publication, stop on version lookup failures, and highlight release safeguards, recovery files, and timezone support in README - [@dblock](https://github.com/dblock).
- [#26](https://github.com/dblock/ruby-gem-release/pull/26): Select a release version with the existing version input, update it through the configured version object before preparation, and replace the version setter API with `set!` (breaking change) - [@dblock](https://github.com/dblock).
- [#27](https://github.com/dblock/ruby-gem-release/pull/27): Document maintainer-approved publication with protected GitHub environments and clarify dispatch permissions - [@dblock](https://github.com/dblock).

## 0.3.1 (2026/11/07)

- [#23](https://github.com/dblock/ruby-gem-release/pull/23): Reject dirty checkouts after dependency installation and commit only staged release preparation changes, preventing generated Bundler artifacts and unrelated files from entering releases - [@dblock](https://github.com/dblock).

## 0.3.0 (2026/11/07)

- [#22](https://github.com/dblock/ruby-gem-release/pull/22): Make the release timezone configurable with a UTC default, use Eastern Time for this project's releases, and prepare version 0.3.0 - [@dblock](https://github.com/dblock).

## 0.2.3 (2026/11/07)

- [#21](https://github.com/dblock/ruby-gem-release/pull/21): Remove dry-run inputs and release context, always publish when dispatched, and test installed release callbacks with isolated publication boundaries (breaking change) - [@dblock](https://github.com/dblock).

## 0.2.2 (2026/11/07)

- [#18](https://github.com/dblock/ruby-gem-release/pull/18): Update README release tags as part of the next development iteration - [@dblock](https://github.com/dblock).
- [#19](https://github.com/dblock/ruby-gem-release/pull/19): Use the incremented version in next development iteration commit messages and update terminology throughout workflows and documentation - [@dblock](https://github.com/dblock).

## 0.2.1 (2026/11/07)

- [#17](https://github.com/dblock/ruby-gem-release/pull/17): Avoid extra blank lines when releasing an empty changelog section and document release adoption and collaborator permissions - [@dblock](https://github.com/dblock).

## 0.2.0 (2026/11/07)

- [#15](https://github.com/dblock/ruby-gem-release/pull/15): Add a Marketplace-ready composite action sharing Ruby release tasks, document action setup and publication, and pin workflow examples to `v0.2.0` - [@dblock](https://github.com/dblock).
- [#16](https://github.com/dblock/ruby-gem-release/pull/16): Preserve release heading depths from `#` through `######` in both changelog formats, without reformatting consumer files - [@dblock](https://github.com/dblock).

## 0.1.0 (2026/11/07)

- [#2](https://github.com/dblock/ruby-gem-release/pull/2): Add reusable gem release workflow and version management Rake tasks - [@dblock](https://github.com/dblock).
- [#5](https://github.com/dblock/ruby-gem-release/pull/5): Add a ruby release logo - [@dblock](https://github.com/dblock).
- [#6](https://github.com/dblock/ruby-gem-release/pull/6): Add release callbacks for project-specific changelog updates - [@dblock](https://github.com/dblock).
- [#8](https://github.com/dblock/ruby-gem-release/pull/8): Add modular version and changelog updates, including comparison reference links, with a shared release context - [@dblock](https://github.com/dblock).
- [#9](https://github.com/dblock/ruby-gem-release/pull/9): Add package, Git, and GitHub Release classes with dry-run-aware publication callbacks, environment-based lifecycle tasks, configurable workflow commands, and Git commit identity inputs - [@dblock](https://github.com/dblock).
- [#10](https://github.com/dblock/ruby-gem-release/pull/10): Organize release classes, documentation, and tests by area; consolidate README configuration and add a reusable workflow reference - [@dblock](https://github.com/dblock).
- [#11](https://github.com/dblock/ruby-gem-release/pull/11): Add a standard Ruby gem workflow with explicit strategies and configurable objects, and move manual callback usage into detailed documentation - [@dblock](https://github.com/dblock).
- [#12](https://github.com/dblock/ruby-gem-release/pull/12): Explain release automation benefits and requirements, clarify version incrementing, simplify the caller example, and move configuration details out of README - [@dblock](https://github.com/dblock).
- [#13](https://github.com/dblock/ruby-gem-release/pull/13): Add a manual project release caller using the standard workflow, with dry runs enabled by default - [@dblock](https://github.com/dblock).
- [#14](https://github.com/dblock/ruby-gem-release/pull/14): Support owner-bound OIDC exchanges for first gem publication with pending trusted publishers - [@dblock](https://github.com/dblock).
