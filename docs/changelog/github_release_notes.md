# `RubyGemRelease::Changelog::GitHubReleaseNotes`

`Changelog::GitHubReleaseNotes` uses GitHub's generated release notes instead of a changelog file. GitHub [builds them](https://docs.github.com/en/repositories/releasing-projects-on-github/automatically-generated-release-notes) from merged pull requests, their authors, and the repository's release notes configuration, not from commit messages. It works with the [standard workflow](../workflow/ruby_gem.md) and needs no Commonmarker.

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/changelog'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::GitHubReleaseNotes.new
).install_tasks
```

The version still comes from the version file or the `version` input, and the next development version is bumped as usual.

## Generation

`release:prepare` generates the notes once, before any file is edited. It calls GitHub's generate-notes API (`POST /repos/OWNER/REPO/releases/generate-notes`) with:

- `tag_name`: `vVERSION`, the version being released;
- `target_commitish`: the captured `SOURCE_COMMIT`;
- `previous_tag_name`: the highest stable `vX.Y.Z` tag reachable from that commit and lower than the release version, when there is one. Without one, GitHub picks its own starting point. The release's own tag is skipped, so a rerun after the tag was pushed asks for the same range.

The call creates no tag or release. An API error stops preparation. Empty notes stop it too: blank lines, headings, HTML comments, and GitHub's trailing `**Full Changelog**: ...` link do not count as notes.

## Recorded Notes

The notes are saved in the [release state](../execution_context.md#state) before any edit. Later steps, and any rerun of `release:prepare` or `release:publish` with the same state, use the saved text without calling GitHub again, even if pull requests, labels, or tags change in between. The GitHub Release gets these exact notes.

Publication never generates notes. A state without them fails before anything is published; run preparation again. A state with notes fails when the workflow's changelog does not generate them.

The release tag keeps the notes. It is an annotated tag whose message is `Release VERSION.`, an empty line, and the notes, without surrounding blank space and with Unix line endings, which is also how the state records them, so every run publishes the same text. A new release job, including an Actions rerun, captures a new state. When the release tag already exists, preparation reads the notes from its message and doesn't call GitHub, so a rerun publishes the same notes even if pull request labels changed. A release tag without notes in that form stops preparation, and an existing tag with different notes stops the checkpoint, instead of mixing sources. A tag signature, for example from `tag.gpgSign`, is not part of the notes.

## Options

- `repository:` (`OWNER/REPO`) defaults to `GITHUB_REPOSITORY`, or to the checkout's GitHub remote.
- `api:` replaces the GitHub API client. It implements `post(path, parameters)` and returns the parsed response. Use [`RSpec::ReleaseNotesAPI`](../testing.md#local-release-notes) in tests.
- `history:` replaces the lookup of the previous release tag. It implements `tag(head:, below:)` and returns a tag name such as `v1.2.3`, or `nil`.

There is no changelog file, so `path:`, `placeholder:`, `sections:`, and other handwritten options raise. `release!` and `prepare_next!` change nothing.

## Requirements

- Full Git history and tags, as `actions/checkout` with `fetch-depth: 0` provides.
- `gh`, authenticated with `GH_TOKEN` or existing credentials. Both Actions interfaces pass their token to preparation. The token needs `contents: write`, which the release already requires.
- The [standard workflow](../workflow/ruby_gem.md). [Semantic releases](../workflow/semantic_ruby_gem.md) generate their own notes and reject this class.

## Other Generators

The standard workflow treats any changelog that implements `generate_notes(release, source_commit:)` the same way. The method returns nonempty Markdown, which the workflow saves once and reuses. Use it for another notes source, such as a command that writes notes. Such an object also implements `release!(release)` and `prepare_next!(release)`, which may do nothing.
