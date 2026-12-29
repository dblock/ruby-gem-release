# Versions and Version References

A version object reads and updates your version without running your code. [Tasks](tasks.md) alone does not require one. For the release version format, see [Versions](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#versions).

## Ruby Constant

```ruby
require 'ruby-gem-release/version/ruby_constant'

version = RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION')
version.read
version.set!('1.2.3')
version.increment!(from: '1.2.3')
```

`path:` and `constant:` are required. The file must have exactly one quoted assignment to the constant. It holds a `MAJOR.MINOR.PATCH` version or a [prerelease](workflow/ruby_gem.md#prereleases) such as `1.2.0.rc1`.

- `set!` and `increment!` write and return the new version, leaving the rest of the file unchanged. An invalid version or ambiguous assignment raises without writing.
- `increment!` bumps the patch, or `part: :minor` or `part: :major`, which reset the lower parts.
- Pass `from: release.version` so retries write the same version instead of bumping twice.
- `next_version(part: :patch, from: read)` computes the version without writing.

From a prerelease, every `part:` moves to the next prerelease of the same version. `1.2.0.rc1` becomes `1.2.0.rc2`, `1.2.0.beta.2` becomes `1.2.0.beta.3`, and `1.2.0.pre` becomes `1.2.0.pre1`. To leave prereleases, call `set!('1.2.0')`.

## Plain Text

For a file that holds only the version and an optional final line ending:

```ruby
require 'ruby-gem-release/version/plain_text'

version = RubyGemRelease::Version::PlainText.new(path: 'VERSION')
```

`path:` defaults to `VERSION`. `VERSION.yml` is not supported. `read`, `set!`, and `increment!` work as in [Ruby Constant](#ruby-constant).

## References

To update versions in other files, such as install snippets, use the [`version_references:` and `release_references:`](workflow/ruby_gem.md#references) workflow keywords.

`Version::References` is for your own version object. It wraps it so that `increment!` also sets the references to the released version, in the next development commit:

```ruby
require 'ruby-gem-release/version/ruby_constant'
require 'ruby-gem-release/version/references'

version = RubyGemRelease::Version::References.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  references: {
    'README.md' => [%r{owner/example@v(?<version>\d+\.\d+\.\d+)(?![\w.+-])}],
    'docs/**/*.md' => [/gem 'example', '(?<version>\d+\.\d+\.\d+)'/]
  }
)
```

- `version:` is required: a `RubyConstant`, a `PlainText`, or your own object with `read`, `set!(value)`, and `increment!(from:)`. A missing method raises at construction. The wrapper has only those methods, and `read` and `set!` do not touch references.
- `references:` is required: file paths or `Dir.glob` patterns mapped to arrays of regular expressions that capture `version`. List only your project's references, not the version value itself.
- Globs skip hidden files and may match nothing. A missing literal path raises. A file selected twice gets all its patterns, in order.
- `increment!` passes `from:`, `part:`, and other keywords to the wrapped object. It reads all reference files before the version changes, so unreadable files and unmatched captures raise first. A later write error can leave partial changes; retry with the same `from:`.
- A match in a file in `.github/workflows` stops the release before publication, because the token of a workflow cannot push the next development commit. It stops whatever token you use. With `next_version: nil`, there is no such commit and no check.

This differs from the workflow keywords: it does not check that every pattern matches.

## Reference Sets

A reference set is what the workflows build from `version_references:` and `release_references:`. You rarely create one.

`ReferenceSet.new(references, name:)` takes file paths or `Dir.glob` patterns mapped to nonempty arrays of regular expressions with a named `version` capture. Anything else raises `ArgumentError` naming `name:`. `+` combines two sets.

`update!(version)` replaces each `version` capture. It reads every file and applies every pattern before writing. It raises without writing when:

- a literal file is missing, or a glob selects no file;
- a match leaves the capture out;
- a pattern matches nothing in its file, or in all the files of its glob;
- a pattern matches in a file in `.github/workflows`. `tag_only: true` accepts one that has the version already.

Errors name the keyword, pattern, and path or glob. Globs skip hidden files. Unchanged files are not written, so a rerun changes nothing. Files are read with Ruby's default encoding, so select only text files.
