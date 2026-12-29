# Changelogs

A changelog object dates the unreleased section, provides the release notes, and starts the next section.

```ruby
require 'ruby-gem-release/changelog'

changelog = RubyGemRelease::Changelog::KeepAChangelog.new(path: 'CHANGELOG.md')
changelog = RubyGemRelease::Changelog::Intridea.new(path: 'CHANGELOG.md')
changelog = RubyGemRelease::Changelog::GitHubReleaseNotes.new
```

| Class                                         | Headings                                                                                                  |
| ---                                           | ---                                                                                                       |
| [`KeepAChangelog`](#keep-a-changelog)         | `## [Unreleased]` and `## [VERSION] - YYYY-MM-DD`, as in [Keep a Changelog](https://keepachangelog.com/). |
| [`Intridea`](#intridea)                       | `## VERSION (Next)` and `## VERSION (YYYY/MM/DD)`, as in this project's [CHANGELOG.md](../CHANGELOG.md).  |
| [`GitHubReleaseNotes`](#github-release-notes) | No file. GitHub generates the notes.                                                                      |

The common rules are in [Changelogs](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#changelogs).

## Common Behavior

This applies to `KeepAChangelog` and `Intridea`. Their parent, `Changelog::Base`, is not for direct use. Both need the optional `commonmarker` gem.

`path:` defaults to `'CHANGELOG.md'`.

| Method               | Does                                                                                                                                                 |
| ---                  | ---                                                                                                                                                  |
| `pending?`           | Returns whether the unreleased section has real notes, without writing. A malformed file raises.                                                     |
| `released?(version)` | Returns whether that version has a release heading. Duplicates raise.                                                                                |
| `release!(release)`  | Turns the unreleased heading into a heading with the [Release](release.md) version and date. Does nothing if already released, so it can be retried. |
| `notes(version)`     | Returns a released section's body, with reference links made inline and trailing link definitions dropped. The file is unchanged.                    |
| `next!(release)`     | Adds an unreleased section for `release.next_version` above the `release.version` section. Safe to retry.                                            |

A new release needs real notes: text, lists, quotes, or nonempty code. Blank lines, headings, HTML, link definitions, and placeholders do not count, and older releases do not count either. There is no empty-release option. The standard workflow checks this when it prepares and validates a release, unless the version is already released.

`release!` and `notes` raise on missing or duplicate headings, and errors name the version and path.

- Headings can use one to six `#`. Edits keep the level. Deeper headings belong to the section.
- Only top-level headings count, not headings in code, HTML, or quotes.
- Unix and Windows line endings work. Mixed endings or lone carriage returns raise.
- Other formatting is kept.

## Keep a Changelog

By default, category headings and older releases are left alone, and a new Unreleased section is empty. See the [sample changelog](../examples/keep_a_changelog/CHANGELOG.md) and [Rakefile](../examples/keep_a_changelog/Rakefile).

### Contribution Templates

If your Unreleased section has a prompt line or a fixed list of categories, set:

```ruby
changelog = RubyGemRelease::Changelog::KeepAChangelog.new(
  placeholder: '* Your contribution here.',
  sections: %w[Added Changed Deprecated Removed Fixed Security]
)
```

- `placeholder:` defaults to `nil`. It must be one nonempty line.
- `sections:` defaults to `[]`. Names must be unique, nonempty, and one line.
- With either set, `release!` removes placeholder lines and empty categories.
- `next!` adds each category in order, one level below the release heading, with the placeholder if set.

### Reference Links

An `[Unreleased]: https://github.com/owner/repo/compare/v1.0.0...HEAD` link is optional. A release updates it and adds a link for the new version. It must be an `http://` or `https://` URL ending in `VERSION...BRANCH`, with an optional tag prefix such as `v`. Other formats, duplicate `[Unreleased]` links, or an existing link for the new version raise without writing. `next!` checks that `[Unreleased]` starts at the released version. Handle other link formats in your own callback.

## Intridea

```ruby
changelog = RubyGemRelease::Changelog::Intridea.new(
  placeholder: '- Your contribution here.',
  date_format: '%Y/%m/%d',
  sections: %w[Features Fixes]
)
```

- `placeholder:` defaults to `'- Your contribution here.'`. Use `'* Your contribution here.'` for the other bullet. It must be one nonempty line. The same text with a different bullet raises instead of being published. Contributors may delete it once there are notes.
- `date_format:` defaults to `'%Y/%m/%d'`. Pass a `strftime` string, or a callable that takes the `Date` and returns a String. The result must be one line with a digit, or `release!` raises before writing. Any parenthesized heading with a digit counts as released, so you can change the format later. `(TBD)` does not count.
- `sections:` is optional. Without it, `next!` copies the last release's subsection headings into the Next section, each with a placeholder, and empty subsections stay in the release. With it, every Next section starts with those subsections and `release!` removes the empty ones. Names must be unique, nonempty, and one line, and the release heading must be level five or less.

`release!` removes placeholder lines. `next!` needs exactly one section for `release.version`, and raises on a Next section for another version.

## GitHub Release Notes

GitHub [generates the notes](https://docs.github.com/en/repositories/releasing-projects-on-github/automatically-generated-release-notes) from merged pull requests, and the changelog file is not read or changed. It works with the [standard workflow](workflow/ruby_gem.md) only and needs no Commonmarker. [Semantic releases](workflow/semantic_ruby_gem.md) generate their own notes and reject it.

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/changelog'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new
).install_tasks
```

It needs:

- Full Git history and tags, as `actions/checkout` with `fetch-depth: 0` provides.
- `gh`, authenticated with `GH_TOKEN` or existing credentials. Both Actions interfaces pass their token. The token needs `contents: write`.

Options:

- `repository:` (`OWNER/REPO`) defaults to `GITHUB_REPOSITORY`, or the checkout's GitHub remote.
- `api:` replaces the GitHub API client. It implements `post(path, parameters)` and returns the parsed response. In tests, use [`RSpec::ReleaseNotesAPI`](testing.md#local-release-notes).
- `history:` replaces the lookup of the previous release tag. It implements `tag(head:, below:)` and returns a tag name such as `v1.2.3`, or `nil`.

`path:`, `placeholder:`, `sections:`, and other changelog file options raise.

### When Notes Are Generated

`release:prepare` generates the notes once, before any file is edited. The range starts at the highest stable `vX.Y.Z` tag below the release version that is reachable from the source commit. A [tag-only release](workflow/ruby_gem.md#tag-only-releases), or one [through a pull request](workflow/ruby_gem.md#releases-through-pull-requests), counts when an earlier commit of the branch was its source. The pull requests of earlier releases, titled `Release X.Y.Z`, are left out of the notes. Without such a tag, GitHub picks the start. An API error or empty notes stop preparation. Headings, HTML comments, and the `**Full Changelog**` link are not notes.

The notes are saved in the [release state](execution.md#state), so later steps use the same text even if pull requests or labels change. Publication never generates notes. Without saved notes it fails before publishing; run preparation again.

The release tag keeps the notes. It is annotated, with the message `Release VERSION.`, an empty line, and the notes. A rerun after the tag was pushed reads them from the tag. A release tag without notes in that form stops preparation, and a tag with different notes stops preservation. A tag signature is not part of the notes.

### Other Generators

The standard workflow accepts any changelog object with `generate_notes(release, source_commit:)` that returns nonempty Markdown, such as one that runs a command. It saves the result once and reuses it. The object also implements `release!(release)` and `next!(release)`, which may do nothing.

## Read-Only Notes

`Changelog::Notes` reads one released section of any changelog, without editing it:

```ruby
require 'ruby-gem-release/changelog/notes'

notes = RubyGemRelease::Changelog::Notes.new(
  path: 'History.md',
  heading: ->(version) { %r{\A## #{Regexp.escape(version)} / \d{4}-\d{2}-\d{2}\z} },
  references: :inline
).read('8.0.0')
```

Pass the result as the release's `notes:`. It needs the optional `commonmarker` gem.

- `path:` defaults to `'CHANGELOG.md'`.
- `heading:` defaults to Intridea date headings. For other formats, pass a callable that returns an anchored regular expression. Exactly one real heading must match.
- `references:` defaults to `:keep`, and takes a Symbol or String. `:inline` makes resolved reference links and images inline and drops trailing link definitions.

The section ends at the next heading of the same or higher level. Empty notes raise. Line endings and formatting are kept, and outer whitespace is stripped.
