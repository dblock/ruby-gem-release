# Design

`ruby-gem-release` provides a reusable GitHub Actions workflow, a composite action, and Ruby release tasks. Projects choose their version and changelog formats. Components are replaceable, but every release publishes in the same order.

## Component Boundaries

| Component                   | Responsibility                                                                 |
| ---                         | ---                                                                            |
| `Workflow::RubyGem`         | Install the manual release tasks.                                              |
| `Workflow::ReviewedRubyGem` | Publish an existing signed tag without editing or pushing Git changes.         |
| `Workflow::SemanticRubyGem` | Pick the version from commits, then publish in the same order.                 |
| `Tasks`                     | Register callbacks, build contexts, and report failures.                       |
| `ExecutionProvider`         | Pass inputs and exports between steps; supply run metadata and authentication. |
| `Workflow::Environment`     | Check the checkout and read package metadata before and after preparation.     |
| `Workflow::State`           | Store callback data in a private JSON file.                                    |
| `Package::RubyGem`          | Read metadata, build reproducibly, and verify the exact gem file.              |
| `Destination::RubyGems`     | Authenticate, check whether the version exists, upload, and wait to see it.    |
| `SourceControl::Git`        | Stage edits, detect concurrent changes, commit, tag, and push.                 |
| `Hosting::GitHubRelease`    | Create the GitHub Release after the remote tag exists.                         |
| `Assets`                    | Build, retain, inventory, and check project files attached to the release.     |
| `Downloads`                 | Download listed files into ignored directories before anything is built.       |
| `Containers`                | Push image archives among the release assets to container registries.          |

Execution platform, registry, and hosting are independent choices. Built-in support covers GitHub Actions, RubyGems, GitHub Releases, and [container images](docs/containers.md). A hosting provider needs only an idempotent `publish!(release, package:)`, which also takes `assets:` when release assets are configured; there is no base class. Class, documentation, and spec paths mirror namespaces.

## Lifecycle and Publication

Both interfaces run one fixed [step order](docs/actions/release.md#execution). Components and hooks can be replaced or added, but they cannot reorder the publication guards.

Registry upload and Git push cannot be atomic together. So a checkpoint saves the built gem and a Git bundle before anything is published. The workflow then downloads that upload again by the ID the upload step returned, through the REST API, and checks its run, attempt, digest, and bytes, so a missing or partial upload stops the release. This reads only the artifact the same attempt just uploaded, so it isn't artifact discovery. Optional [build provenance](docs/actions/release.md#build-provenance) attests every file to publish after that check, through `actions/attest` in YAML, since signing needs the job's OIDC token. Publication then checks that the files it rebuilt are the attested ones. Publication uploads the gem before it pushes the commit and tag together. If the upload fails, nothing is pushed and no GitHub Release is created.

Release steps are idempotent instead of resuming from saved progress. Each rerun checks its own outputs, so there is no recovery state to store, restore, or trust. The rules are in [Verify and Recover](RELEASING.md#verify-and-recover).

Keep both YAML interfaces thin and consistent. The reusable workflow does not reference the composite action by a moving ref, so a pinned release never changes later. Both interfaces and this repository's workflows pin every external action and reusable workflow to a commit SHA with a version comment. Pinning a release by SHA therefore fixes every action that runs with release credentials. Dependabot proposes pin updates. Composite action callers own permissions, runner, environment protection, and concurrency. Commands run with release privileges and must be trusted.

## Preparation and Artifact Guards

What is tested is what is released. Only trusted preparation edits are staged, and publication fails on any later change to the working tree or index instead of staging it. See [Git preparation](docs/source_control/git.md#clean-checkout-and-preparation).

Optional [release assets](docs/assets.md) follow the same rule. A trusted project command builds them on the commit that will be tagged, and the files are copied unchanged into retained storage with an inventory of sizes and SHA-256 digests. The check command runs against those copies, and hosting attaches the same copies. A retry reuses retained files only for the same version and commit, and never replaces a differing hosted asset. The library knows nothing about installers or archive formats, except the image archives that [containers](docs/containers.md) push; selecting, building, and checking them stay project-owned.

[Downloads](docs/download.md) bring in files that other jobs or releases built. They keep the rule that the library never searches for artifacts to recover: a download fetches only the names or globs the project lists, matched against artifacts of the current run, assets of a release tag of the same repository, or a URL pinned by SHA-256. It never reads another run, picks the latest build, or matches the workflow's own `release-gem-*` recovery artifacts, so it is an explicit input like `prepare-artifacts`, not recovery. Files land in empty Git-ignored directories, never overwrite each other, and are checked before anything is built. A record of their digests lets publication in the same attempt reuse them, like the gem manifest; a new attempt downloads again.

The optional [`rgr.json`](docs/configuration.md) only builds keywords of the standard workflows, so Ruby objects stay the one configuration model and win over the file. Its names follow the sibling libraries, and it covers values that JSON can hold, not callbacks or objects.

Lifecycle hooks add checks and project edits without replacing the release order; only preparation hooks may edit files. See the [hook guide](docs/workflow/hooks.md). Already-reviewed signed tags use the separate [reviewed workflow](docs/workflow/reviewed_ruby_gem.md), which shares the hook lifecycle but never commits, tags, pushes, or bumps.

Version and changelog objects edit source text without evaluating it, so formatting is preserved. Changelog parsing loads the optional `Commonmarker` gem, so the core gem needs no native dependencies. Malformed content fails instead of being skipped. Version references in other files work the same way and fail when a pattern matches nothing. See the [version](docs/version/ruby_constant.md), [references](docs/version/references.md), [reference set](docs/version/reference_set.md), and [changelog](docs/changelog/base.md) contracts.

[Container images](docs/containers.md) are the one artifact the library publishes besides the gem and hosted files. The registry client is a small part of the OCI distribution API on Ruby's standard library, so the release job needs no container runtime and no new dependency. It pushes the retained assets and never builds. Images are checked before the tag exists and pushed after the hosted release, because a registry push cannot be atomic with it. Registries are independent, and a rerun completes what is missing. A version tag is never replaced, and moving tags never go back. The GitHub token logs in only to `ghcr.io`, so a wrong or foreign registry never receives it. Other registries name their own login variables. GitHub Enterprise Server registries get no exception, because the release workflows do not support that server.

Release tags never move. [Floating tags](docs/workflow/ruby_gem.md#floating-tags) such as `v1` are separate, opt-in aliases. They move last, after the hosted release, so they never name a release that is incomplete. They never go back, and a tag that no release of its line explains is left for a person to inspect. A later fetch would refuse to overwrite a moved local tag, so Git retries it with only those tags forced.

## Contexts and State

Each Actions step runs in a separate process, so every process rebuilds the workflow from the Rakefile. Callbacks receive a frozen context that is plain data, not a platform client, and domain operations receive only the immutable `Release`. See [execution contexts](docs/execution_context.md) and [tasks](docs/tasks.md).

Persisted state is deliberately minimal: a private file outside the checkout holds only the semantic decision or generated release notes, and the next development version, with no format version or migrations. Corrupt state fails rather than being guessed at.

## Manual and Semantic Workflows

The [manual workflow](docs/workflow/ruby_gem.md) requires explicit version and changelog objects, so nothing about a project's conventions is guessed. [Semantic releases](docs/workflow/semantic_ruby_gem.md) are opt-in. Validation records one immutable decision from the commits since the last stable release tag, and later processes reuse it instead of reanalyzing, so every step publishes the same version and notes. The manual workflow releases from the default branch, or from branches listed by exact name; it never matches a pattern. It also releases [prereleases](docs/workflow/ruby_gem.md#prereleases) in RubyGems syntax, such as `1.2.0.rc1`: RubyGems and the GitHub Release mark them, and the next development version is the next prerelease. Semantic releases reject them, because their versions come from stable tags. A [prerelease channel](docs/workflow/ruby_gem.md#prerelease-channels) releases each passing build of the default branch as the next version with a channel and number, such as `v0.2.0-next.14`, through the same steps. It never commits back: a detached release commit carries the build-only version change, only its new tag is pushed, and tags never move. With `keep:`, a channel deletes its own older GitHub prereleases and their tags, never the current build or the highest build of an unreleased version. The `version` input selects a channel by name, and `channels:` declares each one with values, such as where its builds go. The gem uses RubyGems syntax, `0.2.0.pre.next.14`, and goes to RubyGems only when the channel lists it. The reviewed and semantic workflows reject channels. Other tag formats and other platform adapters are out of scope, as are maintenance branches for semantic releases.

The manual workflow can also take its notes from a generator instead of a changelog file, such as [GitHub's generated release notes](docs/changelog/github_release_notes.md), without changing how the version is chosen. The workflow knows only that the changelog implements `generate_notes`, so other sources fit the same way. Preparation generates the notes once, before any edit, and records them in the state like a semantic decision. Publication reuses the recorded text and never generates again. The annotated release tag keeps the notes in its message, so a rerun after the tag was pushed reads them from the tag; like the tag, they never change. GitHub's request is bounded by the captured source commit and the highest reachable stable release tag, and goes through `gh` like other GitHub API calls. Semantic releases, which already generate their notes, reject a generator.

## Authentication

Authentication happens inside `release:publish`, through the destination's `authenticate!(provider:)` hook, not in a YAML step. This keeps both YAML interfaces registry-neutral and lets custom destinations change authentication without YAML changes. The RubyGems helper does not retry or write credential files. See the [credential contract](docs/workflow/ruby_gems_credentials.md).

Setting up a publisher is a separate, interactive step with its own API key, which the workflow never sees. `release:trust:add` lists before it adds, so a rerun changes nothing. RubyGems has no API for the pending publisher of a new gem and does not allow holding a name with a placeholder for long, so there is no `reserve` or `bootstrap`. See [Trusted Publishing Setup](docs/trusted_publishing.md).

## Testing

The optional `ruby-gem-release/rspec` helper lets projects test their real workflow configuration with local Git, registry, and hosting adapters, without an RSpec runtime dependency. It does not rewrite production tasks or sandbox callbacks. See [Testing Custom Workflows](docs/testing.md); this repository's own suites are described in [CONTRIBUTING.md](CONTRIBUTING.md#tests).

## Self-Release and Artwork

This project releases itself with the manual `publish.yml` caller; see the [self-release walkthrough](examples/self_release/README.md).

`assets/logo.png` is an AI-generated faceted ruby with an upward release arrow, approved by the maintainer. It replaces the original AI-generated ruby rocket from [#5](https://github.com/dblock/ruby-gem-release/pull/5). Neither image has an editable source. The arrow-above-gem layout matches the sibling [JavaScript package release](https://github.com/dblock/npm-package-release) and [Rust crate release](https://github.com/dblock/rust-crate-release) logos. Keep this provenance and the 160-pixel README placement. A replacement should be a centered, text-free, red faceted ruby with an upward release motif on a transparent background. Generation is not deterministic, so inspect the full-size image and README rendering for clipping and legibility.
