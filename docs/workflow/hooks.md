# Lifecycle Hooks

Hooks run your code before or after a release stage in the [standard](ruby_gem.md), [semantic](semantic_ruby_gem.md), and [reviewed](reviewed_ruby_gem.md) workflows. Register them before `install_tasks`:

```ruby
workflow.before(:validate) { |ctx| validate_project_notes(ctx) }
workflow.after(:prepare) { |ctx| update_stable_readme(ctx) }
workflow.after(:next) { |ctx| update_development_readme(ctx) }

workflow.install_tasks
```

Each stage runs its before hooks, the built-in step, then its after hooks, in registration order. After hooks run only if the step succeeded. Hooks add behavior and cannot replace a step.

To remove changelog placeholders or restore categories, use [contribution templates](../changelogs.md#contribution-templates). To update a README section, use the [Markdown section helper](../markdown.md). For a full example, see the [consumer Rakefile](../../examples/lifecycle_hooks/Rakefile) and its [spec](../../examples/lifecycle_hooks/spec/release_spec.rb).

## Context

Hooks receive a read-only context:

- `ctx.workflow`: the configured workflow.
- `ctx.release`: the current release, `nil` before `capture`. Its `next_version` is set after `next`, and stays `nil` without a next development version.
- `ctx.stage`, `ctx.hook` (`:before` or `:after`), and `ctx.hook_index` (from 1).
- `ctx.analysis`: in semantic workflows, the release decision, from the `before(:prepare)` hooks on.

## Order

This is the Actions order. Every stage takes before and after hooks. A Rake task run by hand runs only its own stages.

1. Setup: `capture`, `prepare`, `validate`, `resolve_version`. The `test` command then runs, and has no hooks.
2. Preservation: `preserve`, which wraps `commit`, `download_files`, `build`, `build_assets`, `check_containers`, and `tag`.
3. Publication: `authenticate`, `commit`, `download_files`, `build`, `build_assets`, `tag`, `publish`, `push`, `host`, `publish_containers`, `floating_tags`. A [channel](ruby_gem.md#prerelease-channels) run has `push` before `publish`.
4. Next development version: `next`, `commit_next`, `push_next`, `success`.
5. On failure: `failure`.

Stages for [downloads](../download.md), [assets](../assets.md), [containers](../containers.md), the release host, and [floating tags](ruby_gem.md#floating-tags) run only when configured. `build_assets` also runs for an [SBOM](../assets.md#sbom) without assets. Floating tags move only for stable releases.

In Actions, `commit`, `download_files`, `build`, `build_assets`, and `tag` hooks run twice, in preservation and in publication. `release:publish` run on its own runs them once. `push` pushes the release commit and tag. `push_next` pushes only the development commit.

## Safe Edits and Retries

Edit files only in `prepare` and `next` hooks. Their edits go into the release commit or the next development commit. Use other hooks only to check or observe: publication rebuilds the package, so edits to built files may be lost.

Do not commit, reset, or move the release tag in hooks, or in commands such as `package_command`. The release makes its own commits and tag, and its files must be built from the commit that the tag names. It checks this at each step and stops when `HEAD` or the tag has moved. After the `publish` stage, the gem is already public when it stops.

If a hook raises, the remaining hooks of the stage are skipped and the release stops. Changed files are not rolled back.

Reruns run hooks again, so make them safe to repeat. These hooks are skipped:

- `authenticate`, when the version is already published;
- `host` and `publish_containers`, when `host:` is `nil` or a channel build does not use it;
- `next`, `commit_next`, and `push_next`, when `next_version:` is `nil`;
- `push_next`, for a [release through a pull request](ruby_gem.md#releases-through-pull-requests), and also `commit_next` when its pull request already exists.

Each Actions step reloads the Rakefile and registers hooks again. Nothing is saved between steps.

## Callbacks and Failures

`success:` and `failure:` callbacks run inside their stages, between the before and after hooks. To add checks, use `before(:validate)` or `after(:validate)`. The `validate:` option replaces validation entirely.

A hook exception keeps its class and message, and `failure.error.stage`, `.hook`, and `.hook_index` identify it. When the pull request of a published release cannot be opened, the message also says so. Built-in failures have no hook or index. `failure.phase` is the task or Actions step that failed.
