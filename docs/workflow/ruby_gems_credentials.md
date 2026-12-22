# `RubyGemRelease::Workflow::RubyGemsCredentials`

`RubyGemsCredentials` logs in to RubyGems with [trusted publishing](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#trusted-publishing), so you store no API key. `release:publish` calls it for you, so the workflows need no login step. To set up a publisher, see [Trusted Publishing Setup](../trusted_publishing.md).

The job needs `id-token: write`. Only RubyGems trusted publishing is supported: no API tokens, assumed roles, or other gem servers. Identity tokens come from GitHub Actions. Another [execution provider](../execution.md) must fetch its own token and export values.

## Owner

`RubyGemsCredentials.new(owner: nil, provider: ExecutionProvider.current)` takes an optional RubyGems account ID. Omit it for an existing gem. For a gem's first release, pass the numeric ID from your RubyGems Pending Trusted Publishers page, or set the workflow's `rubygems-owner` input. It names the account that will own the gem, and a matching, unexpired pending publisher is still required. Any other value must be a positive number. Spaces are rejected.

## Configure

`configure!` exchanges the job's identity token, with audience `rubygems.org`, for a short-lived API key. It masks both and exports the key as `RUBYGEMS_API_KEY`, `BUNDLE_GEM__PUSH_KEY`, and `GEM_HOST_API_KEY`. It never creates or changes `~/.gem/credentials`.

The `release:workflow:credentials` task runs `configure!`, reading optional `RUBYGEMS_OWNER_ID`.

## Check

`check!` tests the setup without exporting anything. It returns the token's `repository`, `job_workflow_ref`, and `environment` claims, and the key's `scopes`, `expires_at`, and `owner` when present. It fails unless the key grants `push_rubygem`. The key is discarded and expires after 15 minutes.

RubyGems does not report which gems a publisher covers, so a passing check does not prove that your gem has one.

## Custom Publication Commands

Callbacks run by `release:publish` see the exported variables. A custom publication command must inherit them and read the one its tool uses. `gem push` reads `GEM_HOST_API_KEY`. Do not expect a credentials file or named keys. Never log the key or save it in release artifacts.

A `publish-command` that skips `release:publish` also skips the login, so run `release:workflow:credentials` first. It is simpler to keep the default command and register a Ruby publication callback.

## Errors

Requests use HTTPS with timeouts and no retries. Invalid IDs, failed requests, malformed JSON, and invalid tokens fail before anything is exported. A rejected exchange lists the token's claims. Errors never include tokens or response bodies.
