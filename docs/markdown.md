# Updating Markdown Sections

Use `RubyGemRelease::Markdown::Section` in [hooks](workflow/hooks.md) to keep your wording and version links current:

```ruby
require 'ruby-gem-release/markdown/section'

stable = RubyGemRelease::Markdown::Section.new(
  path: 'README.md', heading: '## Stable Release'
)

workflow.before(:validate) { |_ctx| stable.validate! }
workflow.after(:prepare_release) do |ctx|
  stable.replace!("You're reading the documentation for version #{ctx.release.version}.")
end
```

`heading:` is the exact heading line, with one to six `#`. Exactly one top-level heading must match. Headings in code, quotes, and HTML do not count.

| Method                        | Does                                                                                                                                |
| ---                           | ---                                                                                                                                 |
| `validate!`                   | Checks the heading, without writing.                                                                                                |
| `replace!(body)`              | Replaces everything up to the next heading of the same or higher level, including subsections.                                      |
| `gsub!(pattern, replacement)` | Works like `String#gsub!` on that body only, including subsections and code. Returns `nil` and writes nothing when nothing matches. |

```ruby
stable.gsub!(/version \d+\.\d+\.\d+/, 'version 0.2.0')
```

A missing or duplicate heading, or mixed or unsupported line endings, raises before writing. The rest of the file is kept, new text takes the file's line endings, and repeating a call is safe.

See the [lifecycle hooks example](../examples/lifecycle_hooks/release_notes.rb), and test your wording in [custom workflow specs](testing.md).
