# Working on `ruby-gem-release`

Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup, commands, tests, and PR rules, and [DESIGN.md](DESIGN.md) for the design. This project provides GitHub Actions interfaces and Ruby release tasks, not a general-purpose release service. The registry client in `lib/ruby-gem-release/container/` only publishes a release's image assets; it does not build, pull, or manage images.

## Rules to Keep

Do not break these:

- The reusable workflow lives in `.github/workflows/`, the gem API and Rake tasks in `lib/` and `tasks/`, and specs in `spec/`. The root `action.yml` exposes the same tasks as a composite action.
- Support Ruby 3.3 and newer. Use only public RubyGems, Rake, GitHub Actions, and Trusted Publishing interfaces.
- Keep orchestration reusable; calling repositories configure their own preparation and version bump commands.
- Every release action and callback follows the [rerun rules](RELEASING.md#verify-and-recover). Do not add recovery flags, state restoration, or a completion journal. Never discover artifacts of other runs or the workflow's own `release-gem-*` recovery artifacts or `dry-run-release-gem-*` artifacts; [downloads](docs/download.md) fetch only the artifacts a project names, from the current run. The only exception is the check that reads back, by its ID, the recovery artifact the same attempt just uploaded.
- Keep semantic releases opt-in. Versions come from reachable release tags, not development versions. Record one immutable decision, keep it when recording the next version, and never reanalyze during preparation or publication.
- Keep the manual workflow defaults and publication guards unchanged.
- Keep the reusable workflow and composite action consistent. Pin every external action and reusable workflow to a full commit SHA with a trailing version comment, never a tag or branch.
- Keep authentication selection and artifact upload on failure working.
- Do not stub environment exports or installed-gem loading in the portable consumer specs.
- Profile the test harness before and after changing it; do not assume a speedup.
- Keep the logo, its provenance, and its README placement as described in [DESIGN.md](DESIGN.md#self-release-and-artwork).
- Public parameters take values that say what they mean, not true/false switches. This covers workflow and action inputs, keyword arguments, Rake task arguments, and environment variables given to callbacks. For example, a version such as `1.2.0.rc1` makes a prerelease, not `prerelease: true`. Version `next` selects a channel build. A channel lists where its builds go, as in `publish: %i[github rubygems]`. Attestations are a list of kinds, as in `attestations: build-provenance`, not `attest: true`. `dry-run` is the exception and stays a boolean. Released switches, such as `latest:` on `Hosting::GitHubRelease`, stay until a breaking release replaces them; don't add new ones.

## Safety

- Never dispatch a publishing workflow from PR CI.
- Do not merge, publish, or create release tags without authorization.
- Never force-push `master`.
- Preserve unrelated worktree changes, and never discard changes to clean up.

## Sibling Projects

This is one of several [Releases as Code](https://code.dblock.org/2026/11/12/releases-as-code.html) libraries, whose features we keep uniform. Before you add, change or remove a feature, or fix a bug the others may share, read and follow <https://raw.githubusercontent.com/dblock/releases-as-code/master/CONVENTIONS.md>. If you cannot read it, tell the user.
