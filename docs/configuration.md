# Configuration File

An optional `rgr.json` in the repository root holds the release settings, so the `Rakefile` only loads it:

```ruby
require 'ruby-gem-release/configuration'

RubyGemRelease::Configuration.new.workflow.install_tasks
```

For example, to release only to GitHub and keep the version unchanged after a release:

```json
{ "destinations": ["github"], "next-version": "disabled" }
```

## Settings

| Setting              | Default                                                         | Description                                                                                                                                                                                                                                                                                                       |
| ---                  | ---                                                             | ---                                                                                                                                                                                                                                                                                                               |
| `workflow`           | `numeric`                                                       | `numeric` uses [`Workflow::RubyGem`](workflow/ruby_gem.md), and `semantic` uses [`Workflow::SemanticRubyGem`](workflow/semantic_ruby_gem.md).                                                                                                                                                                     |
| `version-file`       | the only `lib/**/version.rb`                                    | The file that assigns the version.                                                                                                                                                                                                                                                                                |
| `version-constant`   | `VERSION`                                                       | The constant that holds the version.                                                                                                                                                                                                                                                                              |
| `changelog`          | `CHANGELOG.md`                                                  | The changelog. A missing file is skipped, unless this setting or `placeholder` is set, or `changelog-format` names a format.                                                                                                                                                                                      |
| `changelog-format`   | `automatic`                                                     | `automatic`, `intridea`, `keep-a-changelog`, `disabled`, or `github-release-notes`. `automatic` reads the headings of the changelog. `github-release-notes` never reads the changelog. A `semantic` release writes its own notes to `changelog`, and takes only `automatic` or `disabled`, without `placeholder`. |
| `placeholder`        | the format's own                                                | The line that starts the next changelog section.                                                                                                                                                                                                                                                                  |
| `next-version`       | `patch`, or `disabled` for `semantic` or without branch updates | `patch`, `minor`, `major`, or `disabled`.                                                                                                                                                                                                                                                                         |
| `branch-updates`     | `push`                                                          | What a release does to its branch: `push` pushes the release commits, `pull-request` pushes the tag and [opens a pull request](workflow/ruby_gem.md#releases-through-pull-requests), and `none` pushes [only the tag](workflow/ruby_gem.md#tag-only-releases).                                                    |
| `tag-updates`        | `commit`                                                        | What a release tags: `commit` tags a commit with the edits of the release, and `none` edits nothing and tags the [source commit](workflow/ruby_gem.md#tag-the-source-commit). `none` needs `branch-updates` set to `none`.                                                                                        |
| `destinations`       | `["rubygems", "github"]`                                        | Where a stable release goes. `["github"]` is a [GitHub-only release](workflow/ruby_gem.md#github-only-releases).                                                                                                                                                                                                  |
| `channels`           | none                                                            | [Prerelease channels](workflow/ruby_gem.md#prerelease-channels), such as `{ "next": {} }`. A channel takes `destinations`, which defaults to `["github"]`, and `keep`.                                                                                                                                            |
| `branches`           | the default branch                                              | The exact names of the [branches](workflow/ruby_gem.md#branches) that releases may run from.                                                                                                                                                                                                                      |
| `floating-tags`      | none                                                            | [Floating tags](workflow/ruby_gem.md#floating-tags), such as `["major", "minor"]`.                                                                                                                                                                                                                                |
| `version-references` | none                                                            | Other files that hold the version. See [Version References](#version-references).                                                                                                                                                                                                                                 |
| `release-references` | none                                                            | Files that point at the latest release.                                                                                                                                                                                                                                                                           |
| `sbom`               | none                                                            | The [SBOM](assets.md#sbom) to attach to the GitHub Release: `{ "generate": "cyclonedx" }` to [generate](assets.md#generated-sbom) one, with an optional `include` list of [your own files](assets.md#include-your-own-files), or the path of one that the build writes, such as `pkg/example.spdx.json`.          |

An unknown setting or a bad value fails before the release starts. `channels` and `branches` work only with `numeric`. `timezone` is not a setting here; set it with the [workflow input](actions/release.md#timezone). See [Configuration](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#configuration) for the keys shared with other libraries.

## Version References

Each entry names a `file`, which may be a glob, and a `pattern`, a Ruby regular expression with a `(?<version>)` capture:

```json
{ "version-references": [{ "file": "README.md", "pattern": "example@v(?<version>[0-9.]+)" }] }
```

A match in a file in `.github/workflows` stops the release. See [References](workflow/ruby_gem.md#references).

## Ruby Settings

A keyword given to `workflow` replaces the file's setting. Use keywords for what JSON cannot hold, such as callbacks, objects, [assets](assets.md), [downloads](download.md), and [containers](containers.md):

```ruby
RubyGemRelease::Configuration.new.workflow(validate: ->(_context) { sh 'bundle exec rake spec' }).install_tasks
```

Pass a path to `Configuration.new` to read another file, which must exist. Then run tasks and [hooks](workflow/hooks.md) as usual.
