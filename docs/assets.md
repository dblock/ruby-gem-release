# `RubyGemRelease::Assets`

Attaches files that your project builds, such as installers, archives, or checksums, to the GitHub Release next to the gem. Pass an `Assets` object as `assets:` to [`Workflow::RubyGem`](workflow/ruby_gem.md), [`Workflow::SemanticRubyGem`](workflow/semantic_ruby_gem.md), or [`Workflow::ReviewedRubyGem`](workflow/reviewed_ruby_gem.md):

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/assets'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  assets: RubyGemRelease::Assets.new(
    files: ['pkg/assets/*'],
    package_command: ['bundle', 'exec', 'rake', 'assets:package'],
    artifact_check_command: ['bundle', 'exec', 'rake', 'assets:check', 'DIR={artifact-directory}']
  )
).install_tasks
```

Without `assets:`, releases are unchanged.

## Settings

| Keyword                   | Meaning                                                                                     |
| ---                       | ---                                                                                         |
| `files:`                  | Required repository-relative globs that select the files to attach.                         |
| `package_command:`        | Trusted command that builds the files, as an array of arguments. Optional with `download:`. |
| `artifact_check_command:` | Required trusted command that checks the retained copies, as an array of arguments.         |

`directory:` sets the release data directory and defaults to `RELEASE_DATA_DIR`, like [`Package::RubyGem`](package/ruby_gem.md#directory); pass `directory: provider.directory` with a custom execution provider. The inventory takes its name from the first package archive, so a custom package must produce gem files.

Commands are argument arrays, not shell strings; they run without a shell from the repository root. Wrap a pipeline in `['bash', '-c', '...']` if you need one. The workflow's `package:` keyword is the gem package object, so the asset build command is named `package_command:`.

## Order

During the checkpoint and again during publication, after the release commit and the gem build and before the tag, the workflow runs the `build_assets` [lifecycle stage](workflow/hooks.md):

1. `package_command` runs on the exact commit that will be tagged, after any [downloads](download.md). It receives `SOURCE_DATE_EPOCH`, the time of the source commit after capture, so it can build reproducibly.
2. Each glob in `files:` must match at least one regular file. Matches under `.git` and directories are skipped. Symbolic links, and files reached through one, fail. File names must use only letters, digits, `.`, `_`, `+`, and `-`, starting with a letter or digit, so GitHub keeps them unchanged. They must be distinct and must not collide with the gem file names, `release.gem`, `release.json`, `release.bundle`, or the inventory.
3. The files are copied unchanged to `release-assets/` in the release data directory (`RUNNER_TEMP` on Actions), next to an inventory named `NAME-VERSION.assets.json`. It lists the gem name, version, release commit, and each file's name, size, and SHA-256. The inventory is attached too.
4. `artifact_check_command` runs against the retained copies, not your build output. Afterwards their checksums are verified again, so a check that changes them fails.

Neither command may leave changes in the working tree; write outputs to ignored paths, such as `pkg/`. A failure in any step stops the release before tagging and before anything is published.

## Check Command Values

These placeholders are replaced in `artifact_check_command` arguments, and the same values are set as environment variables for both commands:

| Placeholder            | Environment               | Value                                 |
| ---                    | ---                       | ---                                   |
| `{artifact-directory}` | `RELEASE_ASSET_DIRECTORY` | Absolute path of the retained copies. |
| `{release-version}`    | `RELEASE_VERSION`         | Version being released.               |
| `{release-commit}`     | `RELEASE_COMMIT`          | Commit that will be tagged.           |

Placeholders are replaced in `package_command` arguments as well. Command output streams to the job log.

## Retries and Preservation

Publication runs the stage again in a new process. When the retained inventory matches the release version, gem name, and current commit, the files are reused without running `package_command`, and `artifact_check_command` checks them again. Retained files from another commit, a changed file, or a nonempty `release-assets/` directory without an inventory fail; remove the directory to rebuild. A failed copy leaves no partial directory. A new Actions attempt runs on a new runner and builds again, so make `package_command` reproducible: a rebuilt asset that differs from one already hosted stops the release.

The workflow and composite action preserve `release-assets/` in the recovery artifact with the gem and bundle; see [Recovery Artifacts](actions/release.md#recovery-artifacts).

## Hosting

The default [`Hosting::GitHubRelease`](hosting/github_release.md#release-assets) attaches the retained files and the inventory after verifying them again. On a retry, a hosted asset with the same SHA-256 is reused, and a missing one is uploaded. A hosted asset with the same name and different content is never replaced: publication stops with an error. Custom hosting objects receive the `Assets` object as `assets:` in `publish!(release, package:, assets:)` only when assets are configured; call `assets.artifacts(release)` for the verified paths.
