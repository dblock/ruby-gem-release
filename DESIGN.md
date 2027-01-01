# Design

The [Releases as Code design](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md) specifies the release behavior. This document covers only how `ruby-gem-release` implements it for Ruby gems, and [where it differs](#differences-from-the-specification).

`ruby-gem-release` provides a reusable GitHub Actions workflow, a composite action, and Ruby release tasks. Projects choose their version and changelog formats. Components are replaceable, but every release publishes in the same order.

## Component Boundaries

| Component                       | Responsibility                                                                  |
| ---                             | ---                                                                             |
| `Workflow::RubyGem`             | Install the manual release tasks.                                               |
| `Workflow::ReviewedRubyGem`     | Publish an existing signed tag without editing or pushing Git changes.          |
| `Workflow::SemanticRubyGem`     | Pick the version from commits, then publish in the same order.                  |
| `Tasks`                         | Register callbacks, build contexts, and report failures.                        |
| `ExecutionProvider`             | Pass inputs and exports between steps; supply run metadata and authentication.  |
| `Workflow::Environment`         | Check the checkout and read package metadata before and after preparation.      |
| `Workflow::State`               | Store callback data in a private JSON file.                                     |
| `Package::RubyGem`              | Read metadata, build reproducibly, and verify the exact gem file.               |
| `Publisher::RubyGems`           | Authenticate, check whether the version exists, upload, and wait to see it.     |
| `SourceControl::Git`            | Stage edits, detect concurrent changes, commit, tag, and push.                  |
| `SourceControl::ReleaseHistory` | Read which releases belong to a branch, including those that pushed only a tag. |
| `ReleaseHost::GitHub`           | Create the GitHub Release after the remote tag exists.                          |
| `Assets`                        | Build, retain, inventory, and check project files attached to the release.      |
| `Sbom`                          | Check the project's SBOM and retain the copy that is published and signed.      |
| `GeneratedSbom`                 | Generate the SBOM of the built gems, images, and included files, and retain it. |
| `Downloads`                     | Download listed files into ignored directories before anything is built.        |
| `ContainerPublisher`            | Push image archives among the release assets to container registries.           |

Execution platform, registry, and release host are independent choices. Built-in support covers GitHub Actions, RubyGems, GitHub Releases, and [container images](docs/containers.md). A release host needs only an idempotent `publish!(release, package:)`, which also takes `assets:` when release assets are configured; there is no base class. Class, documentation, and spec paths mirror namespaces.

## Lifecycle and Publication

Both interfaces run one fixed [step order](docs/actions/release.md#execution), exposed as Rake tasks. Components and hooks can be replaced or added, but they cannot reorder the publication guards. Publication uploads the gem, then pushes the commit and tag together, so a failed upload pushes nothing. A prerelease channel pushes its tag first, to hold the build number. A [tag-only release](docs/workflow/ruby_gem.md#tag-only-releases) pushes only its tag, after the gem, and can [tag the source commit](docs/workflow/ruby_gem.md#tag-the-source-commit) instead of a commit of its own. A [release through a pull request](docs/workflow/ruby_gem.md#releases-through-pull-requests) also pushes only its tag after the gem, and its bump step then pushes a `release/` branch and opens the pull request.

The `preserve` step saves the built gem and a Git bundle as a workflow artifact before anything is published. The workflow downloads that upload again by the ID the upload step returned, through the REST API, and checks its run, attempt, digest, and bytes. This reads only what the same attempt uploaded, so it is not artifact discovery. [Build provenance](docs/actions/release.md#build-provenance) is attested after that check through `actions/attest` in YAML, since signing needs the job's OIDC token. Publication rebuilds the files and checks that they are the attested ones, and that every requested kind was made. An SBOM is a second attestation over the same subjects, because `actions/attest` takes one predicate for each step. It signs a copy of the retained SBOM at a fixed path, since an empty `sbom-path` would silently sign provenance instead. A container image is attested by its index digest, which the release computes from the retained archives with the same code that writes the index to the registry. The index bytes must therefore never change for the same image.

Release steps do not resume from saved progress. Each rerun checks its own outputs, so there is no recovery state to resume from or trust. Preparation only records which files it edited, so that a failure before the release commit can put them back. A checkout with changes that the release did not make is never restored by a later step. The rules are in [Verify and Recover](RELEASING.md#verify-and-recover).

Keep both YAML interfaces thin and consistent. The reusable workflow does not reference the composite action by a moving ref, so a pinned release never changes later. The workflows name every external action by its full version tag, and `.github/workflows/actions.lock` locks each to a commit. GitHub runs only the locked commits, and rejects one that is not reachable from its tag in the action's own repository. The lockfile does not cover the composite action or calls to reusable workflows in other repositories, so those keep a commit SHA with a version comment, and the composite action's commits match the lockfile. So pinning a release by SHA fixes every action that runs with release credentials. Dependabot proposes updates. Composite action callers own permissions, runner, environment protection, and concurrency.

## Ruby Specifics

Each Actions step runs in a separate process, so every process rebuilds the workflow from the Rakefile. Callbacks receive a frozen [context](docs/execution.md) that is plain data, not a platform client, and domain operations receive only the immutable `Release`. See [tasks](docs/tasks.md).

A new run of a semantic release that pushes only its tag finds the release that its source commit already has when it captures the checkout. It passes that version to the later steps in `RELEASE_FINISH_VERSION`, like an explicit version.

Persisted state is a private file outside the checkout. It holds only the semantic decision or generated release notes, and the next development version, with no format version or migrations. Corrupt state fails rather than being guessed at.

Version and changelog objects edit source text without evaluating it, so formatting is preserved. Changelog parsing loads the optional `Commonmarker` gem, so the core gem needs no native dependencies. See the [version](docs/versions.md) and [changelog](docs/changelogs.md) contracts. Release notes can also come from any changelog object that implements `generate_notes`.

[`rgr.json`](docs/configuration.md) only builds keywords of the standard workflows, so Ruby objects stay the one configuration model and win over the file. It holds values that JSON can express, not callbacks or objects.

The registry client for [container images](docs/containers.md) is a small part of the OCI distribution API on Ruby's standard library, so the release job needs no container runtime and no new dependency. GitHub Enterprise Server registries get no exception, because the release workflows do not support that server.

A later fetch would refuse to overwrite a moved [floating tag](docs/workflow/ruby_gem.md#floating-tags), so Git retries it with only those tags forced.

A [generated SBOM](docs/assets.md#generated-sbom) is made from the built gems, before the tag. They have the release version and the runtime dependencies. The lockfile can still have the gem at its development version, and has the gems of every group. `bundler-sbom` is a dependency at an exact version, so a new version of it changes the output only with an update of the library. It is loaded only to generate an SBOM. Its `bundle sbom` command names the document after the directory, at version `0.0.0`. The library calls its class instead, and sets the main component, time, and serial number. The packages of [container images](docs/assets.md#images-in-a-generated-sbom) come from the apk and dpkg databases in the image layers. They are text files with few fields, and a scanner would be another tool to install and pin. The library cannot recognize programs that were only copied into an image, so a project [includes a file](docs/assets.md#include-your-own-files) that lists them. `Globs` finds those files itself, because `Dir.glob` skips hidden files, accepts malformed patterns, and compares letter case as the file system does.

[Downloads](docs/download.md) never match the workflow's own `release-gem-*` recovery artifacts. A record of their digests lets publication in the same attempt reuse them, like the gem manifest.

Authentication happens inside `release:publish`, through the publisher's `authenticate!(provider:)` hook, not in a YAML step. This keeps both YAML interfaces registry-neutral and lets custom publishers change authentication without YAML changes. The [RubyGems helper](docs/workflow/ruby_gems_credentials.md) does not retry or write credential files.

[Publisher setup](docs/trusted_publishing.md) is a separate, interactive step with its own API key, which the workflow never sees. `release:trust:add` lists before it adds, so a rerun changes nothing. It then reads the branch rules with the `gh` login of the person who runs it, to recommend a `branch_updates:` setting.

The optional [`ruby-gem-release/rspec`](docs/testing.md) helper tests a project's real workflow configuration with local Git, registry, and release host adapters, without an RSpec runtime dependency. It does not rewrite production tasks or sandbox callbacks. This repository's own suites are described in [CONTRIBUTING.md](CONTRIBUTING.md#tests).

## Differences from the Specification

- Ruby has the [reviewed workflow](docs/workflow/reviewed_ruby_gem.md), which publishes an existing signed tag and never commits, tags, pushes, or bumps.
- Ruby projects [configure releases in Ruby](docs/workflow/ruby_gem.md). The Ruby API takes explicit version and changelog objects instead of detecting them. `rgr.json` detects them.
- Workflow commands such as `test` and `prepare` are shell commands, and so is `system-setup-command`.
- With [`tag_updates: :none`](docs/workflow/ruby_gem.md#tag-the-source-commit), the gemspec reads the released version from `RGR_RELEASE_VERSION`, so the version file can stay a placeholder for RubyGems releases and channels too. The check of the built gem stops a release whose gemspec does not. The variable is set after Bundler has loaded, because Bundler would otherwise write the version to `Gemfile.lock`. For the same reason, the `validate` and `test` steps do not get it. The `validate:` callback reads `ctx.release.version` instead, and the test step reads `RELEASE_VERSION`.
- A semantic release with `tag_updates: :none` needs a disabled changelog, because semantic releases do not take GitHub generated notes.
- The timezone is the workflow `timezone` input, not an `rgr.json` key.
- There is no `verify` command. Publication checks that RubyGems shows the gem as its last step.
- A channel's `keep:` keeps the highest build of each unreleased version, which numbers the next build.
- RubyGems has no API for a new gem's pending publisher, so there is no `reserve` or `bootstrap`. See [New Packages](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#new-packages).

## Self-Release and Artwork

This project releases itself with the manual `publish.yml` caller; see the [self-release walkthrough](examples/self_release/README.md).

`assets/logo.png` is an AI-generated faceted ruby with an upward release arrow, approved by the maintainer. It replaces the original AI-generated ruby rocket from [#5](https://github.com/dblock/ruby-gem-release/pull/5). Neither image has an editable source. The arrow sits above the gem, the layout of the Releases as Code logos. Keep this provenance and the 160-pixel README placement. A replacement should be a centered, text-free, red faceted ruby with an upward release motif on a transparent background. Generation is not deterministic, so inspect the full-size image and README rendering for clipping and legibility.
