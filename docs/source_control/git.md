# `RubyGemRelease::SourceControl::Git`

The Git side of a release. The workflows use it for you; call it from your own callbacks:

```ruby
git = RubyGemRelease::SourceControl::Git.new
git.commit!(release)
git.tag!(release)
git.push!(release)
```

Common rules are in [Git and Tags](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#git-and-tags). Failed commands raise without retries. Publish the gem before the push, as in [Release Order](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#release-order); a failed push then needs [recovery](../../RELEASING.md#verify-and-recover). A [prerelease channel](../workflow/ruby_gem.md#prerelease-channels) pushes its tag before the gem. A new version must be [higher than the branch's releases](../workflow/ruby_gem.md#version).

## Options

`Git.new(branch: nil, remote: 'origin', directory: nil, branch_updates: :push, tag_updates: :commit)`:

- `branch:` defaults to `DEFAULT_BRANCH`, or the remote's default branch. The standard workflow passes a [listed branch](../workflow/ruby_gem.md#branches).
- `directory:` holds the Git bundle and the staged-tree snapshot. It defaults to a nonempty `RELEASE_DATA_DIR` or a new temporary directory. Separate Ruby processes must share it.
- `branch_updates:` is `:push`, `:pull_request` for a [release through a pull request](#releases-through-pull-requests), or `:none` for a [tag-only release](#tag-only-releases).
- `tag_updates:` is `:commit`, or `:none` to [tag the source commit](../workflow/ruby_gem.md#tag-the-source-commit), which needs `branch_updates: :none`.

`configure!(name:, email:)` sets the commit identity for this checkout only. It defaults to `ruby-gem-release` and `ruby-gem-release@localhost`; blank values or line breaks raise. The workflows use the GitHub bot on Actions.

## Clean Checkout and Preparation

`check_clean!` raises on any tracked change, staged or not, and any untracked file that is not ignored. The error lists the paths. Delete generated files, restore changes, or ignore dependency output. Both Actions interfaces check after installing dependencies and before loading the gemspec.

`stage_release! { ... }` does the same for the edits of a release, and remembers their paths. When the block, or anything later before `commit!`, fails, `restore_release!` puts those files back, and leaves and lists new files and other changes.

`stage_changes! { ... }` requires a clean checkout, runs your trusted block, and stages every changed path, including added, renamed, and deleted files. Without a block, it stages current changes. It saves the staged tree, so files staged later cannot slip into the release. If the block raises, nothing is staged. Do not call it during publication to accept unexpected test output.

## Commit, Tag, and Push

| Method                                                  | Does                                                                                                                                              |
| ---                                                     | ---                                                                                                                                               |
| `head`, `timestamp(commit)`                             | The current commit, and the committer time of a commit in Unix seconds.                                                                           |
| `check_current!(expected: head, allow_ancestor: false)` | Fetches the branch and tags and raises if the branch moved. `allow_ancestor:` lets a rerun use the original source commit.                        |
| `commit!(release)`                                      | Commits staged preparation, if any. It never stages. Unstaged or untracked files, or an index that differs from the saved preparation, raise.     |
| `tag!(release)`                                         | Tags the release commit and writes `release.bundle`. Raises if the build changed the checkout, the branch moved, or the tag is on another commit. |
| `commit_next!(release)`                                 | Commits staged edits as `Prepare next development iteration, VERSION`. There must be changes.                                                     |
| `push!(release)`                                        | Pushes the release commit and tag atomically. After `commit_next!`, pushes only that commit. It never force-pushes or moves release tags.         |

Reruns are safe. Matching commits, tags, and remote refs are reused, and a branch that already contains the release is never rewound. Unrelated new commits raise before publication. `tag_commit(version)` and `next_iteration(release)` read back existing commits.

## Annotated Tags

`tag!(release, notes:)` creates an annotated tag with the message `Release VERSION.`, an empty line, and the notes. An existing tag is reused only with the same notes. `release_notes(version)` reads them back, and returns `nil` for no tag, a lightweight tag, or another message. [Generated release notes](../changelogs.md#github-release-notes) use both.

## Prerelease Channels

In a [channel](../workflow/ruby_gem.md#prerelease-channels) run, when `INPUT_VERSION` names the channel or equals `RELEASE_CHANNEL_VERSION`, version `0.2.0.pre.next.14` gets the tag `v0.2.0-next.14`. `commit!` detaches the checkout first, so no local branch moves. `tag!` and `push!` only require the source commit to still be on the branch. `push!` pushes only the tag, and fails when another run pushed it first. Later fetches skip tags. Capture numbers builds with `tag_commits(pattern)`, `tags_from(commit, pattern)`, `tags_with(commit, pattern)`, and `released_from(tag)`. `tags_from` lists the tags released from a commit with the current `tag_updates`, `tags_with` those whose history has it, and `released_from` returns the commit that a tag was released from.

## Tag-Only Releases

With `branch_updates: :none`, `commit!` detaches the checkout first, so no local branch moves, and adds a `Branch-Updates: none` trailer to the release commit. `push!` pushes only the tag. The source commit must be on the remote branch, which can have moved on. `tag!` and `push!` raise when another run pushed the tag first. `release_from(commit, version: nil)` returns the stable release made from a commit, the highest one without a version, or `nil`. It has `version` and `commit`.

With `tag_updates: :none` as well, `commit!` makes no commit, and `tag!` tags the source commit. `check_unchanged!` raises and names the files when anything changed, except files that Git ignores. `commit!` calls it too. `release_from` and `tags_from` then find only tags on the commit itself.

## Releases Through Pull Requests

With `branch_updates: :pull_request`, `commit!`, `tag!`, and `push!` work as in a [tag-only release](#tag-only-releases), with a `Branch-Updates: pull-request` trailer. `commit_next!` commits on top of the release commit, or uses the one that the `release/` branch already has. These methods serve the pull request:

- `unmerged_release` returns the last release of the branch when its tagged commit is not in the branch yet, or `nil`.
- `push_release_branch!(release)` pushes the checked-out commit to `release/vVERSION`. It never moves an existing branch, and raises when the branch has other commits.
- `changed_since_source?(path)` says whether a file changed on the branch after the source commit.

## Floating Tags

`floating_tags!(version, kinds)` moves the [floating tags](../workflow/ruby_gem.md#floating-tags) of a stable release to the current commit, which the remote `vVERSION` tag must point at, and returns the tags now there. It holds a lease on each value it read. A fetch that fails because such a tag moved is repeated with only the floating tags forced.
