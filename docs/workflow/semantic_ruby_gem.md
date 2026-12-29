# `RubyGemRelease::Workflow::SemanticRubyGem`

The semantic workflow picks the next version from commit messages instead of handwritten changelog notes. See [semantic releases](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#semantic-releases). You run it like the [standard workflow](ruby_gem.md), and nothing triggers it automatically.

```ruby
require 'ruby-gem-release/workflow/semantic_ruby_gem'

RubyGemRelease::Workflow::SemanticRubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION')
).install_tasks
```

Install only one workflow. The provider, package, publisher, Git, release host, and callbacks are replaceable, and [lifecycle hooks](hooks.md) work. It accepts [`assets:`](ruby_gem.md#assets), [`download:`](ruby_gem.md#download), [`sbom:`](ruby_gem.md#sbom), [`destinations:`](ruby_gem.md#github-only-releases), and [`floating_tags:`](ruby_gem.md#floating-tags) as the standard workflow does.

## History and Versions

- The last release is the highest stable `vMAJOR.MINOR.PATCH` tag reachable from the current commit. A [tag-only release](#tag-only-releases), or one [through a pull request](#releases-through-pull-requests), counts when the commit it was made from is reachable. Prerelease, build-metadata, other-format, and unreachable tags do not count.
- Check out full history. Shallow checkouts fail.
- Commits after that tag are analyzed, or all commits without one. The first release is `1.0.0`.
- An explicit `version` input releases even without releasable commits. It must be higher than the last release. Any version must also be higher than every release tagged on the branch's history, so a prerelease such as `v2.0.0.rc1` blocks a lower analyzed version.

To change the first version:

```ruby
semantic = RubyGemRelease::SemanticRelease.new(
  selector: RubyGemRelease::SemanticRelease::VersionSelector.new(first_version: '0.1.0')
)

RubyGemRelease::Workflow::SemanticRubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  semantic_release: semantic
).install_tasks
```

## Conventional Commits

The default analyzer reads [Conventional Commits](https://www.conventionalcommits.org/) headers, such as `type(scope)!: description`, and `BREAKING CHANGE:` or `BREAKING-CHANGE:` notes. The highest match wins:

| Commit                                            | Release |
| ---                                               | ---     |
| Breaking change                                   | Major   |
| `feat`                                            | Minor   |
| `fix`, `perf`, or a Git revert of an older change | Patch   |
| Anything else                                     | None    |

A commit and its revert in the analyzed range cancel out, even with an abbreviated hash. Without a releasable commit or an explicit `version`, validation fails, whatever the changelog holds.

Custom rules use symbol keys and shell-style globs (`File.fnmatch?`):

```ruby
analyzer = RubyGemRelease::SemanticRelease::ConventionalCommits.new(
  rules: [
    { type: 'docs', scope: 'api*', release: :patch },
    { scope: 'no-release', release: false }
  ]
)

semantic = RubyGemRelease::SemanticRelease.new(analyzer: analyzer)
```

A rule matches the `type`, `scope`, and `subject` strings and the boolean `breaking` and `revert`, and all of its selectors must match. `release:` is `:major`, `:minor`, `:patch`, or `false`. Matching rules replace the defaults for that commit: the highest release wins, otherwise `false` suppresses it.

An optional `validate:` callback receives the context of the prepared release. It must raise or return `false` on invalid state.

## Notes and Changelog

The notes group features, fixes, performance improvements, and other changes with short commit hashes, and list breaking changes separately. Canceled reverts are left out. Headers are escaped for Markdown, and breaking-change text keeps its Markdown. A forced release with no commits gets an explicit-version note. The GitHub Release uses these notes unchanged. Custom hosting must use them too.

By default, the notes go into `CHANGELOG.md`, created if missing, as a `## VERSION (YYYY/MM/DD)` section above earlier ones. The rest of the file is unchanged. Do not point this at a changelog with a handwritten pending section. Duplicate headings and empty notes fail, and no unreleased section is added.

Set `changelog: nil` to skip the file. A custom `changelog:` object implements `release!(release)`, using `release.notes`, and also `next!(release)` when `next_version:` is set. Handwritten changelog classes do not switch to generated notes. [`GitHubReleaseNotes`](../changelogs.md) is rejected.

## Floating Tags

`floating_tags: %i[major minor]` moves tags such as `v1` and `v1.2` to each stable release. See [Floating Tags](ruby_gem.md#floating-tags).

## Development Iterations

By default, `next_version:` is `nil`: nothing is bumped after the release, and [version references](ruby_gem.md#references) change only in the release commit. Set it to `:patch`, `:minor`, or `:major` to commit and push the next version. The next release still counts from the release tags.

```ruby
RubyGemRelease::Workflow::SemanticRubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  next_version: :patch
).install_tasks
```

## Releases Through Pull Requests

With `branch_updates: :pull_request`, a release [opens a pull request](ruby_gem.md#releases-through-pull-requests) that brings the changelog to the branch. The commits and the merge of that pull request are left out when the next version is chosen. If you squash it, keep the title `Release X.Y.Z`.

## Tag-Only Releases

With `branch_updates: :none`, a release [pushes only its tag](ruby_gem.md#tag-only-releases). The generated notes go into the changelog of the tagged commit, not into the one on the branch. No version input or changelog section is needed.

With [`tag_updates: :none`](ruby_gem.md#tag-the-source-commit) as well, the tag is on the source commit. The release then writes no changelog, so it needs `changelog: nil`. Its notes are still in the GitHub Release.

A new run on a commit that already has a stable release finishes that release. If the commit has several, it finishes the highest. It keeps the date of the release commit. To release another version from the same commit, pass it as the `version` input.

## State and Callbacks

`release:prepare` records the decision once, with `ctx.record_analysis!`, before it edits anything. Later steps read it as `ctx.analysis` and never analyze again:

| Field                              | Value                                                                                               |
| ---                                | ---                                                                                                 |
| `head`                             | The analyzed commit.                                                                                |
| `last_release`                     | `nil`, or a frozen hash with string keys `tag`, `version`, and `commit`.                            |
| `commits`                          | Every analyzed commit, including canceled ones, as frozen hashes with `sha` and the full `message`. |
| `release_type`, `version`, `notes` | All `nil` when nothing is released.                                                                 |
| `explicit_version`                 | The forced version, if any.                                                                         |

If `SOURCE_COMMIT`, the explicit input, or the prepared version changes, the release fails before publication. Separate processes must keep `RELEASE_STATE_FILE` in private storage and pass the captured inputs. A corrupt state file fails the release. A failure report skips it with a warning and still reports the original error.

## Replacing Providers

`SemanticRelease.new` takes replaceable providers:

| Provider    | Contract                                                                                                                                           |
| ---         | ---                                                                                                                                                |
| `history:`  | `read(head:)` returns `{ last_release:, commits: }` with the string-keyed shapes above.                                                            |
| `analyzer:` | `analyze(commits)` returns `"major"`, `"minor"`, `"patch"`, or `nil`.                                                                              |
| `selector:` | `select(last_release:, release_type:, explicit_version:)` receives the last version string or `nil`, and returns a stable version string or `nil`. |
| `notes:`    | `generate(commits:, version:, last_release:)` returns nonempty Markdown for a selected release.                                                    |

With `branch_updates: :none` or `:pull_request`, `read` also gets `tag_only: true`. It must then count releases that pushed only their tag, which are not ancestors of `head`. A custom `semantic_release:` object passes the same keyword from `analyze` to `read`.

Results are validated, copied, and frozen. A custom history provider must check default-branch ancestry and return complete history. No provider may publish, change Git refs, or weaken selection checks. See the [GitLab example](../../examples/gitlab_semantic_release/README.md), whose platform adapters are unfinished.

## Compatibility and Scope

The stable-release behavior follows [semantic-release v25.0.9](https://github.com/semantic-release/semantic-release/tree/v25.0.9), [commit-analyzer v13.0.1](https://github.com/semantic-release/commit-analyzer/tree/v13.0.1), and [release-notes-generator v14.1.1](https://github.com/semantic-release/release-notes-generator/tree/v14.1.1), without their JavaScript plugins, presets, or templates. It needs no Node.

Not supported: maintenance branches (`branches:`), [prerelease channels](ruby_gem.md#workflows-with-channels) (`channels:`), prereleases, other tag formats, and other CI platforms. A prerelease `version`, in the input or the repository, fails validation, except that a [tag-only release](#tag-only-releases) ignores the one in the repository. Use the [standard workflow](ruby_gem.md#prereleases) for prereleases.
