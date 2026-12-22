# Lifecycle Hooks

Hooks run your code before or after a release stage in the [standard](ruby_gem.md), [semantic](semantic_ruby_gem.md), and [reviewed](reviewed_ruby_gem.md) workflows. Register them before `install_tasks`:

```ruby
workflow.before(:validate) { |ctx| validate_project_notes(ctx) }
workflow.after(:prepare_release) { |ctx| update_stable_readme(ctx) }
workflow.after(:prepare_next) { |ctx| update_development_readme(ctx) }

workflow.install_tasks
```

Each stage runs its before hooks, the built-in step, then its after hooks, in registration order. After hooks run only if the step succeeded. Hooks add behavior and cannot replace a step.

To remove changelog placeholders or restore categories, use [contribution templates](../changelogs.md#contribution-templates). To update a README section, use the [Markdown section helper](../markdown.md). For a full example, see the [consumer Rakefile](../../examples/lifecycle_hooks/Rakefile) and its [spec](../../examples/lifecycle_hooks/spec/release_spec.rb).

## Context

Hooks receive a read-only context:

- `ctx.workflow`: the configured workflow.
- `ctx.release`: the current release, `nil` before `capture`. Its `next_version` is set after `prepare_next`, and stays `nil` without a next development version.
- `ctx.stage`, `ctx.hook` (`:before` or `:after`), and `ctx.hook_index` (from 1).
- `ctx.analysis`: in semantic workflows, the release decision, after `validate`.

## Order

This is the Actions order. Every stage takes before and after hooks. A Rake task run by hand runs only its own stages.

1. Setup: `capture`, `validate`, `prepare_release`, `resolve_version`. The `test` command then runs, and has no hooks.
2. Checkpoint: `checkpoint`, which wraps `commit_release`, `download_files`, `build_package`, `build_assets`, `check_containers`, and `tag_release`.
3. Publication: `authenticate`, `commit_release`, `download_files`, `build_package`, `build_assets`, `tag_release`, `publish_registry`, `push_release`, `publish_hosted_release`, `publish_containers`, `move_floating_tags`.
4. Next development version: `prepare_next`, `commit_next`, `push_next`, `success`.
5. On failure: `failure`.

Stages for [downloads](../download.md), [assets](../assets.md), [containers](../containers.md), hosting, and [floating tags](ruby_gem.md#floating-tags) run only when configured. Floating tags move only for stable releases.

In Actions, `commit_release`, `download_files`, `build_package`, `build_assets`, and `tag_release` hooks run twice, in the checkpoint and in publication. `release:publish` run on its own runs them once. `push_release` pushes the release commit and tag. `push_next` pushes only the development commit.

## Safe Edits and Retries

Edit files only in `prepare_release` and `prepare_next` hooks. Their edits go into the release commit or the next development commit. Use other hooks only to check or observe: publication rebuilds the package, so edits to built files may be lost.

If a hook raises, the remaining hooks of the stage are skipped and the release stops. Changed files are not rolled back.

Reruns run hooks again, so make them safe to repeat. These hooks are skipped:

- `authenticate`, when the version is already published;
- `publish_hosted_release` and `publish_containers`, when hosting is off or a channel build does not use it;
- `prepare_next`, `commit_next`, and `push_next`, when `next_version:` is `nil`.

Each Actions step reloads the Rakefile and registers hooks again. Nothing is saved between steps.

## Callbacks and Failures

`success:` and `failure:` callbacks run inside their stages, between the before and after hooks. To add checks, use `before(:validate)` or `after(:validate)`. The `validate:` option replaces validation entirely.

A hook exception keeps its class and message, and `failure.error.stage`, `.hook`, and `.hook_index` identify it. Built-in failures have no hook or index. `failure.phase` is the task or Actions step that failed.
