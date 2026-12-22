# `RubyGemRelease::Release`

A frozen value with the version, date, and notes of the release in progress. Callbacks read it as `ctx.release` from their [context](execution.md#context), and release operations take it as an argument.

```ruby
tasks.prepare do |ctx|
  puts ctx.release.version
  puts ctx.release.date
end
```

| Reader            | Value                                                                                                                                                                                                                                                                                                                |
| ---               | ---                                                                                                                                                                                                                                                                                                                  |
| `version`         | The version being released. Before preparation, the selected version or else the gemspec version; later, the prepared gemspec version.                                                                                                                                                                               |
| `gemspec_version` | The gemspec version when the workflow started. It is not the last published version.                                                                                                                                                                                                                                 |
| `next_version`    | The next development version, or `nil`. The standard workflow sets it after that commit is pushed.                                                                                                                                                                                                                   |
| `date`            | A Ruby `Date`, captured once in the configured `timezone` (default UTC; `America/New_York` follows Eastern daylight saving time).                                                                                                                                                                                    |
| `notes`           | Markdown notes, or `nil`. [Semantic](workflow/semantic_ruby_gem.md) and [generated](changelogs.md#github-release-notes) notes are set here. The standard workflow adds changelog notes before publication. With `changelog: nil`, the standard workflow sets `Release X.Y.Z.`. Without notes, GitHub generates them. |

The constructor requires `version:`, `gemspec_version:`, and `date:`, and takes `next_version:` and `notes:`. It does no time zone conversion.

`with_version(version)`, `with_next_version(version)`, and `with_notes(notes)` return copies and leave the original unchanged. A copy does not reach later tasks; to pass the next version on, call [`ctx.record_next_version!`](execution.md#state).
