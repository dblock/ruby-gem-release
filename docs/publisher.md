# Publishers

A publisher logs in to a package registry, checks for an existing version, and uploads. `RubyGemRelease::Publisher::RubyGems` is the default and the only built-in one. It publishes to `rubygems.org`. Archives are built and checked by a [package](packages.md).

```ruby
require 'ruby-gem-release/publisher/ruby_gems'

publisher = RubyGemRelease::Publisher::RubyGems.new(verification_attempts: 12, verification_delay_seconds: 10)
```

Pass `publisher:` to [`Workflow::RubyGem`](workflow/ruby_gem.md). Callbacks read it as `ctx.workflow.publisher`. For manual callbacks, pass the same `package:` and `publisher:` to `Tasks.install` and use them in your publish callback, as in [Custom Callbacks](usage.md#custom-callbacks).

## RubyGems

`published?(release, package:)` compares the registry's SHA-256 for the gem's name and version with the archive. A 404 returns `false` and a match returns `true`. A missing or different checksum, a malformed response, or any other status raises. Lookups use HTTPS, a 10-second connect timeout, a 30-second read timeout, no retries, and no credentials.

`publish!(release, package:)` does nothing if the exact archive is already published. Otherwise it runs `gem push`. If the push fails, it succeeds only when a recheck finds the exact archive. It never rebuilds or rereads an edited gemspec.

The `release:publish` task logs in first, with [Trusted Publishing](workflow/ruby_gems_credentials.md) when the workflow selected `rubygems` authentication. Otherwise, existing credentials are kept. Set up credentials yourself before calling `publish!` directly.

## Visibility Check

RubyGems can accept a push before it serves the new version. `verify_visible!(release, package:)` looks for the exact archives, up to `verification_attempts` times (default 6, from 1 to 60), waiting `verification_delay_seconds` seconds between looks (default 5, from 0 to 60). The workflows call it last, after the Git push and the GitHub Release. Manual publish callbacks call it themselves.

A version that is still missing prints a warning, a GitHub Actions annotation in Actions, and the release succeeds. Check it later instead of publishing again. A different checksum or a failed lookup raises at once, which fails the publish step before the next development version is pushed. A rerun finishes it without uploading again. See [Verification](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#verification).

After an upload with an unknown result, rerun as described in [Verify and Recover](../RELEASING.md#verify-and-recover).

## Custom Publishers

Subclass `RubyGemRelease::Publisher`. A workflow has one publisher. [GitHub Releases](release_host/github.md) are separate.

| Method                               | Contract                                                                                                                                                             |
| ---                                  | ---                                                                                                                                                                  |
| `published?(release, package:)`      | Change nothing. Return `true` only when the registry proves the exact archive is there, `false` only when it confirms absence, and raise otherwise. The base raises. |
| `publish!(release, package:)`        | Check first and skip an exact match. Upload `package.artifact(release)` only when it is confirmed missing. Never rebuild, overwrite, or blindly retry.               |
| `verify_visible!(release, package:)` | Optional. Check that the registry shows the archive.                                                                                                                 |
| `authenticate!(provider:)`           | Log in using the execution provider. The base does nothing and keeps existing credentials.                                                                           |
| `authentication`                     | A built-in login method, `'rubygems'` or `nil` (the base). Other values raise. It is exported as `RELEASE_AUTH_MODE`.                                                |

`release:publish` calls `authenticate!` before the publish callback, so you need no YAML step. Without a publish callback, no authentication runs. An authentication error counts as a publication failure.

The standard workflow publishes to the registry before it pushes the commit and tag, so an upload error stops before the push. A [prerelease channel](workflow/ruby_gem.md#prerelease-channels) pushes its tag first. See [Release Order](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#release-order).
