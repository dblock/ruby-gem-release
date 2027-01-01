# Working on `ruby-gem-release`

Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup, commands, tests, and PR rules, and [DESIGN.md](DESIGN.md) for the design and how it differs from the [specification](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md). This project provides GitHub Actions interfaces and Ruby release tasks, not a general-purpose release service. The registry client in `lib/ruby-gem-release/container_target/` only publishes a release's image assets; it does not build, pull, or manage images.

## Rules to Keep

Do not break these:

- The reusable workflow lives in `.github/workflows/`, the gem API and Rake tasks in `lib/` and `tasks/`, and specs in `spec/`. The root `action.yml` exposes the same tasks as a composite action.
- Support Ruby 3.3 and newer. Use only public RubyGems, Rake, GitHub Actions, and Trusted Publishing interfaces.
- Keep orchestration reusable; calling repositories configure their own preparation and version bump commands.
- Every release action and callback follows the [rerun rules](RELEASING.md#verify-and-recover). Do not add recovery flags, state restoration, or a completion journal; the one exception is restoring the files a release edited when it fails before its commit. Never discover artifacts of other runs or the workflow's own `release-gem-*` recovery artifacts or `dry-run-release-gem-*` artifacts; [downloads](docs/download.md) fetch only the artifacts a project names, from the current run. The only exception is the check that reads back, by its ID, the recovery artifact the same attempt just uploaded.
- Keep semantic releases opt-in. Versions come from the release tags that belong to the branch, which `SourceControl::ReleaseHistory` reads, not from development versions. Record one immutable decision, keep it when recording the next version, and never reanalyze during preparation or publication.
- With `branch_updates: :pull_request`, never push to the release branch, and never force a `release/` branch.
- Keep the manual workflow defaults and publication guards unchanged.
- Keep the reusable workflow and composite action consistent. Follow the [GitHub Actions](https://github.com/dblock/releases-as-code/blob/master/CONVENTIONS.md#github-actions) convention: workflows name each action by its full version tag, and `.github/workflows/actions.lock` locks it to a commit. The composite action and calls to reusable workflows in other repositories keep a full commit SHA with a trailing version comment. Run `gh actions-lock` after adding a workflow or an action, and never edit the lockfile by hand.
- Keep authentication selection and artifact upload on failure working.
- Do not stub environment exports or installed-gem loading in the portable consumer specs.
- Profile the test harness before and after changing it; do not assume a speedup.
- Keep the logo, its provenance, and its README placement as described in [DESIGN.md](DESIGN.md#self-release-and-artwork).
- Follow the specification's [Public Parameters](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#public-parameters) rule in workflow and action inputs, keyword arguments, Rake task arguments, and environment variables given to callbacks. A channel lists where its builds go, as in `destinations: %i[github rubygems]`. `dry-run` is the only boolean. Released switches, such as `latest:` on `ReleaseHost::GitHub`, stay until a breaking release replaces them.

## Safety

- Never dispatch a publishing workflow from PR CI.
- Do not merge, publish, or create release tags without authorization.
- Never force-push `master`.
- Preserve unrelated worktree changes, and never discard changes to clean up.

## Sibling Projects

This is one of several [Releases as Code](https://code.dblock.org/2026/11/12/releases-as-code.html) libraries, whose features we keep uniform. Before you add, change or remove a feature, or fix a bug the others may share, read and follow <https://raw.githubusercontent.com/dblock/releases-as-code/master/CONVENTIONS.md>. If you cannot read it, tell the user.
