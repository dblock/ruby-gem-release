# Execution Contexts and Providers

Callbacks receive a context, `ctx`, with the release data. An execution provider connects the release tasks to the platform they run on and creates these contexts.

```ruby
tasks.prepare do |ctx|
  puts ctx.step.id
  puts ctx.release.version
  puts ctx.steps['validate']&.outcome
end
```

## Context

Validation, preparation, publication, next development iteration, and success callbacks get a context. Failure callbacks get a `ReleaseFailure` whose `context` works the same way. It is a frozen snapshot, not a runner or a data store.

The class is `RubyGemRelease::ReleaseHookContext::GitHub` on GitHub Actions and `RubyGemRelease::ReleaseHookContext` elsewhere, unless you pass a provider.

| Reader          | Value                                                                                                                              |
| ---             | ---                                                                                                                                |
| `release`       | The frozen [`Release`](release.md). `nil` in a failure callback if capture did not finish, and in hooks before capture.            |
| `stage`         | In [lifecycle hooks](workflow/hooks.md), the stage, with `hook` (timing) and `hook_index` (position). `nil` in ordinary callbacks. |
| `failure`       | In failure hooks, the `ReleaseFailure`. Its `error` is the exception.                                                              |
| `step`          | The running step. See [Steps](#steps).                                                                                             |
| `steps`         | Earlier steps by ID. See [Steps](#steps).                                                                                          |
| `workflow`      | The configured workflow. See [Workflow](#workflow).                                                                                |
| `run`           | Run details on GitHub Actions, otherwise `nil`. See [GitHub Run](#github-run).                                                     |
| `analysis`      | The frozen [semantic release](workflow/semantic_ruby_gem.md) decision, or `nil`.                                                   |
| `release_notes` | Frozen generated notes, or `nil`.                                                                                                  |

### Steps

`ctx.step.id` is the running Actions step, from `RELEASE_STEP_ID`, or the task name, such as `release:prepare`, if unset. Several Rake tasks in one custom command share it. Commit, build, tag, upload, and push inside publication are not separate steps.

On Actions, `ctx.steps` is a frozen hash by step ID. Each entry has `id`, `outcome` (the original result), and `conclusion` (after `continue-on-error`): `success`, `failure`, `cancelled`, `skipped`, or `nil`. The running step has no outcome yet. A missing entry means not seen, not skipped.

Both Actions interfaces pass the steps in `RELEASE_STEPS_JSON` before each configurable command. It is not live and may include other caller steps. Without it, `ctx.steps` is empty. Invalid JSON raises. Step outputs and credentials are not kept. Plain Rake has no step history.

### Workflow

`ctx.workflow` is the [`Workflow::RubyGem`](workflow/ruby_gem.md) from your Rakefile, with `version`, `changelog`, `package`, `publisher`, `git`, `host`, and `provider` readers. These are the real objects. With manual [`Tasks.install`](tasks.md) it is `nil` unless you pass `workflow:`.

### GitHub Run

`ctx.run` has `repository`, `ref`, `sha`, `run_id`, `run_attempt`, `job_id`, `workflow_name`, and `workflow_ref` as frozen strings, `nil` when unset. `sha` is the triggering commit, not necessarily `HEAD` after release commits. Tokens and event payloads are never copied.

### Failure

`failure.phase` names the failed step, and `failure.context.step.id` the running failure callback. `failure.error` is the exception. Its `stage`, `hook`, and `hook_index` name the failing stage or hook, across processes, or are `nil` outside a lifecycle stage. Release data may be missing after an early failure. Failure callbacks cannot run before Ruby setup.

## State

Use these methods to pass values to later callbacks. Earlier snapshots do not change.

| Method                              | Saves                                                                                                                                                                               |
| ---                                 | ---                                                                                                                                                                                 |
| `ctx.record_next_version!(version)` | The next development version. The standard workflow records it after the next-version commit is pushed, or its pull request is open. Custom callbacks must record it after success. |
| `ctx.record_analysis!(decision)`    | A validated `SemanticRelease::Decision`, once. Semantic validation does this.                                                                                                       |
| `ctx.record_release_notes!(notes)`  | Nonempty notes, once. The standard workflow does this for a [changelog that generates notes](changelogs.md#other-generators).                                                       |

A state holds either an analysis or release notes, never both. Saved notes appear as `ctx.release.notes`.

On Actions, capture creates a private state file in `RUNNER_TEMP` and exports its path as `RELEASE_STATE_FILE`. A missing or corrupt file, an invalid version, or unexpected or missing fields raise instead of resetting. Each capture gets its own file. Failure reporting leaves out unreadable state with a warning and keeps the original error.

Without a state file, callbacks of one `Tasks` object share state only within one process. Custom shell commands must keep `RELEASE_STATE_FILE` and call the recording methods.

## Providers

Pass `provider:` to [`Workflow::RubyGem`](workflow/ruby_gem.md), [`Tasks.install`](tasks.md), or [`Workflow::Environment`](workflow/environment.md). `ExecutionProvider.current` returns `ExecutionProvider::GitHub` when `GITHUB_ACTIONS=true`, and the base `RubyGemRelease::ExecutionProvider` otherwise. An explicit provider wins. No GitLab provider is included.

Changing the provider does not change hosting. The standard workflow defaults to [GitHub Releases](release_host/github.md). Pass `host:` or `host: nil` yourself.

### Base Provider

The base reads its `environment:` argument, default `ENV`:

- `fetch(name, *defaults)` reads a value.
- `ref` reads a full Git ref from `SOURCE_REF`.
- `directory` reads an optional `RELEASE_DATA_DIR`.
- The Git identity is `ruby-gem-release` and `ruby-gem-release@localhost`, unless `GIT_USER_NAME` and `GIT_USER_EMAIL` are set.
- `export(values)` checks names and single-line string values, then updates the current environment only.
- `context(**attributes)` creates a frozen base context, `step_id(task)` returns the task name, and `failed_steps` returns `[]`.
- `output(name, value)` does nothing.
- `oidc_token(audience:)` raises `NotImplementedError`, and `mask(value)` does nothing.

### GitHub Provider

`ExecutionProvider::GitHub` reads `GITHUB_REF` and `RUNNER_TEMP`, takes a `workflow_run` channel build's branch from the event payload at `GITHUB_EVENT_PATH`, uses the GitHub bot as the default Git identity, and adds step results and run details to contexts.

- `workflow_run?` is true when `workflow_run` started the job. Capture then accepts only a channel build. It is false in the base provider.
- `export(values)` also appends to `GITHUB_ENV` for later steps. Capture exports the runner directory as `RELEASE_DATA_DIR`.
- `output(name, value)` appends to `GITHUB_OUTPUT`, as an output of the step.
- `oidc_token(audience:)` requests an OpenID Connect token from the Actions token endpoint. It replaces any audience in the URL, requires HTTPS, has timeouts, does not retry, and raises on a malformed response without showing its body. The workflow must grant `id-token: write`.
- `mask(value)` hides a secret in Actions logs.

The [RubyGems credentials exchange](workflow/ruby_gems_credentials.md) uses both.

The reusable workflow and composite action still handle checkout, Ruby setup, environment protection, concurrency, summaries, and artifact uploads.

### Custom Providers

Subclass the base and supply its ref, temporary directory, export transport, context, step IDs, and failed step IDs. Exported values must be readable through `fetch` in the current process and reach later steps. Separate processes must share them and the artifact directory. Put platform I/O in the provider, not the context.

Implement `oidc_token(audience:)` and `mask(value)` to use Trusted Publishing on your platform. Custom registries can keep preconfigured credentials.

Your pipeline still owns setup, concurrency, release approval, conditional steps, summaries, and recovery-artifact uploads.
