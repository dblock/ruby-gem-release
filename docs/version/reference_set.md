# `RubyGemRelease::Version::ReferenceSet`

The files that [`version_references:` and `release_references:`](../workflow/ruby_gem.md#references) update. Workflows build it from those keywords; you rarely create one yourself.

`ReferenceSet.new(references, name:)` takes a hash of file paths or `Dir.glob` patterns to nonempty arrays of regular expressions with a named `version` capture. Anything else raises `ArgumentError` naming `name:`.

`update!(version)` replaces each `version` capture with the version. It reads every file and applies every pattern before writing anything. It raises without writing when a literal file is missing, a glob selects no file, or a match leaves the capture out. It also raises when a pattern matches nothing in its file, or in all the files of its glob; one matching file of a glob is enough. Errors name the keyword, pattern, and path or glob. Globs skip hidden files. A file selected more than once gets all its patterns, in order. Files that don't change are not written, so a rerun with the same version changes nothing. Files are read with Ruby's default encoding, so select only text files.

`+` combines two sets, as the workflow does for the release commit. Each pattern keeps the keyword it came from.

[`Version::References`](references.md) works differently. It wraps a version object and updates references in the next development commit. It doesn't check that every pattern matches. A reference set updates the release commit, and fails on a pattern that matches nothing.
