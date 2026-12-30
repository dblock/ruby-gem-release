# `RubyGemRelease::Workflow::Environment`

`Environment` checks the release context and exports values for later steps. [Tasks](../tasks.md) call it for you. `Environment.new` takes optional `provider:` (an [execution provider](../execution.md)), `branches:`, `channels:`, `sbom:`, the SBOM that the workflow publishes, and the `branch_updates:` and `tag_updates:` settings.

## Configure

`configure!` exports the composite action's inputs to `GITHUB_ENV`. It writes the attestation kinds on one line, so that publication knows which were asked for. It checks the timezone, the attestation kinds in `INPUT_ATTESTATIONS`, and any channel name in `INPUT_VERSION`, and rejects line breaks in values. The reusable workflow sets these values itself.

## Capture

`capture!(package:)` records the starting point of a release. It fails unless:

- the ref is the default branch, or one of the [listed `branches:`](ruby_gem.md#branches);
- the checkout is clean, and the remote branch has not diverged from it;
- the timezone and any attestation kinds are valid;
- there is an `sbom:` if the attestation kinds include `sbom`;
- a run that `workflow_run` starts is a build of a listed channel;
- the release is tag-only or a channel build if `INPUT_COMMIT` is set;
- a channel named in `INPUT_VERSION` is listed in `channels:`;
- an [exact build version](ruby_gem.md#exact-build-version) of a listed channel is the build that the commit gets.

It also sets the local Git identity and reads the package version. It exports:

| Variable                  | Value                                                                                                                                                                                                                                                                                                          |
| ---                       | ---                                                                                                                                                                                                                                                                                                            |
| `TZ`                      | The timezone, `UTC` by default.                                                                                                                                                                                                                                                                                |
| `GEMSPEC_PATH`            | The package's gemspec path, or empty.                                                                                                                                                                                                                                                                          |
| `RELEASE_DATA_DIR`        | The provider's directory for release data.                                                                                                                                                                                                                                                                     |
| `GEMSPEC_VERSION`         | The version before the release.                                                                                                                                                                                                                                                                                |
| `RELEASE_DATE`            | Today's date in `TZ`, computed once.                                                                                                                                                                                                                                                                           |
| `SOURCE_COMMIT`           | The checkout commit before preparation, not the commit that is later tagged.                                                                                                                                                                                                                                   |
| `SOURCE_DATE_EPOCH`       | The committer time of `SOURCE_COMMIT`. It sets package timestamps.                                                                                                                                                                                                                                             |
| `INPUT_COMMIT`            | The `commit` input, or empty. Later steps compare it with the source commit of an existing release.                                                                                                                                                                                                            |
| `RELEASE_STATE_FILE`      | A private [state](../execution.md#state) file, or empty when state stays in memory.                                                                                                                                                                                                                            |
| `RELEASE_FINISH_VERSION`  | The version that a semantic release [with only a tag](semantic_ruby_gem.md#tag-only-releases) or [through a pull request](semantic_ruby_gem.md#releases-through-pull-requests) already released from this commit, or empty. `RELEASE_DATE` is then the date of its release commit. Not set for other releases. |
| `RELEASE_CHANNEL_VERSION` | The gem version of a [channel](ruby_gem.md#prerelease-channels) run, such as `0.2.0.pre.next.14`, or empty.                                                                                                                                                                                                    |

## Resolve

`resolve!(package:, publisher:)` runs after preparation and before tests. It fails if the prepared version differs from `INPUT_VERSION`, `RELEASE_CHANNEL_VERSION`, `RELEASE_FINISH_VERSION`, or the semantic decision. It stages the prepared files, or with `tag_updates: :none` fails if any file changed, and exports `RELEASE_VERSION` and `RELEASE_AUTH_MODE`. Any later change to the files fails the release. An already published version does not fail here.

## Environment

Inputs are `INPUT_GEMSPEC_PATH`, `INPUT_VERSION`, `GIT_USER_NAME`, `GIT_USER_EMAIL`, `DEFAULT_BRANCH`, and optional `TZ` and `INPUT_COMMIT`. `INPUT_COMMIT` is the [`commit` input](../actions/release.md#release-an-earlier-commit), which the workflow has already checked. The timezone must exist under `/usr/share/zoneinfo`. `configure!` also exports `RUBYGEMS_OWNER_ID`. For defaults, see the [workflow reference](../actions/release.md).
