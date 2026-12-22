# `RubyGemRelease::SourceControl::Git`

Handles the Git side of a release: clean and current checks, staging, the release commit and tag, a Git bundle (a one-file copy of the release for inspection), and pushes.

## Branch and Remote

`Git.new(branch: nil, remote: 'origin', directory: nil)` uses `DEFAULT_BRANCH` or the remote's default branch. Pass `branch:` to release from another branch, as the standard workflow does for a [listed branch](../workflow/ruby_gem.md#branches). `directory:` holds the bundle and the staged-tree snapshot; it defaults to a nonempty `RELEASE_DATA_DIR` or a new temporary directory, created on first use. Separate Ruby processes must share it, as both Actions interfaces do through their execution provider.

## Configure

`configure!(name:, email:)` sets the commit identity for this checkout only. Direct calls default to `ruby-gem-release` and `ruby-gem-release@localhost`; blank values or line breaks raise. The workflow passes the execution provider's identity, the GitHub bot on Actions.

## Head

`head` returns the current commit. `timestamp(commit)` returns its committer time in Unix seconds, used for reproducible package timestamps.

## Check Current

`check_current!(expected: head, allow_ancestor: false)` fetches the remote branch and tags and raises if the branch moved. Capture allows an ancestor, so a rerun can use the original source commit after its release advanced the branch.

## Commit

`commit!(release)` commits staged preparation changes, if any; it never stages. Unstaged changes, untracked files that are not ignored, or an index that differs from the saved preparation raise. It keeps the source commit (`SOURCE_COMMIT` in the workflow) for later checks. An existing release tag is reused only when its whole tree matches.

## Clean Checkout and Preparation

`check_clean!` raises on any tracked change, staged or not, and any untracked file that is not ignored. Ignore rules apply, but tracked files are never exempt. The error lists the paths and suggests deleting generated files, restoring changes, or ignoring dependency output. Both Actions interfaces call it after installing dependencies and before loading the gemspec or editing files.

`stage_changes! { ... }` requires a clean checkout, runs your trusted preparation block, and stages every changed path, including added, renamed, and deleted files, with literal Git arguments. Without a block, it stages current changes; the workflow does this after the `prepare` command, before tests. It saves the staged tree as `prepared-tree`, so files staged later cannot slip into the release. If the block raises, nothing is staged. Do not call it during publication to accept unexpected test output.

## Tag

`tag!(release)` raises if the build changed the checkout or the branch moved, reuses a tag only when it points at the release commit, and writes `release.bundle`. A tag on another commit raises.

`tag!(release, notes:)` creates an annotated tag instead, with the message `Release VERSION.`, an empty line, and the notes without surrounding blank space and with Unix line endings. Other lines, such as ones that start with `#`, are kept. An existing tag is reused only when it keeps the same notes, and a tag that keeps notes is not reused without them. `release_notes(version)` reads them back from an annotated tag in that form, without any signature, and returns `nil` when there is no tag, a lightweight tag, or another message. [Generated release notes](../changelog/github_release_notes.md) use both.

## Commit Next

`commit_next!(release)` commits staged edits for a nonempty `next_version`, as `Prepare next development iteration, 0.5.1` for `0.5.1`. There must be changes. A rerun reuses a commit right after the release only when its version and full tree match; anything else raises.

## Push

`push!(release)` rechecks the remote branch, then pushes the release commit and tag in one atomic push. After `commit_next!`, it pushes only the next-version commit. It never force-pushes or moves release tags.

In a [prerelease channel](../workflow/ruby_gem.md#prerelease-channels) run, when `INPUT_VERSION` names the channel, a channel version such as `0.2.0.pre.next.14` gets the tag `v0.2.0-next.14`. Later fetches skip tags, so a tag that another run pushed does not replace the local one. `commit!` detaches the checkout first, so no local branch moves. `tag!` and `push!` require only that the source commit is still on the branch, which may have moved on. `push!` pushes only the tag, never the branch, and fails, naming the tag, when another run pushed it first. `tag_commits(pattern)` lists the tags matching a pattern with their commits, and `parents(commit)` lists the parents of a commit; capture uses them to number the build.

Reruns are safe: matching remote refs are skipped and a branch that already contains the release is never rewound. `tag_commit(version)` and `next_iteration(release)` read back existing commits; no state or artifact is restored. Unrelated new commits still raise before publication.

## Errors

`move_floating_tags!(version, kinds)` moves the [floating tags](../workflow/ruby_gem.md#floating-tags) of a stable release to the current commit, which the remote `vVERSION` tag must point at, and returns the tags now there. It is the only push that moves a ref, and it holds a lease on each value it read. When a fetch fails because such a tag moved, it is repeated with only the floating tags forced.

Failed commands raise without retries. Publish the gem before the atomic push, as in [Usage](../../README.md#usage): the gem then always exists before its tag, but a failed push needs recovery.
