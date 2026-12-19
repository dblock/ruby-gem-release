# `RubyGemRelease::Destination::RubyGems`

The default [`Destination`](../destination.md): publishes to `rubygems.org`. Building and checking the archive is done by [`Package::RubyGem`](../package/ruby_gem.md).

## Check Version

`published?(release, package:)` looks up the built gem's name and version on RubyGems and compares the registry's `sha` with the archive's SHA256. HTTP 404 returns `false` and a match returns `true`. A missing or different checksum, a malformed response, or any other status raises. Lookups use HTTPS, a 10-second connect timeout, a 30-second read timeout, no retries, and no credentials.

## Publish

`publish!(release, package:)` does nothing if the exact archive is already published; otherwise it runs `gem push`. If the push fails, it succeeds only when a recheck finds the exact archive. It never rebuilds or rereads an edited gemspec.

Set up credentials before calling `publish!` directly. The `release:publish` task first calls `authenticate!(provider:)`. When the workflow selected `rubygems` authentication, this uses [`RubyGemsCredentials`](../workflow/ruby_gems_credentials.md) for Trusted Publishing, optionally bound to an owner for a pending publisher. Credentials go into the environment, not a file. Otherwise, existing credentials are kept.

## Verify Visibility

RubyGems can accept a push before it serves the new version. `verify_visible!(release, package:)` looks the exact archives up, up to `verification_attempts` times (default 6, from 1 to 60), waiting `verification_delay` seconds between looks (default 5, from 0 to 60). Pass the bounds when you construct the destination and give it to the workflow as `destination:`. The workflows call it last, after the Git push and the hosted release, so a slow registry never holds back the tag. Manual publish callbacks call it themselves, as in [Detailed Usage](../usage.md#custom-callbacks).

```ruby
require 'ruby-gem-release/destination/ruby_gems'

RubyGemRelease::Destination::RubyGems.new(verification_attempts: 12, verification_delay: 10)
```

It looks again only while a version is missing. A different checksum or a failed lookup raises at once. That fails the publish step after the Git push and the hosted release, so the next development version isn't pushed; a rerun finishes it. If a version still isn't visible after the last look, it prints a warning, as a GitHub Actions annotation in Actions, and the release succeeds, because RubyGems accepted the upload. Check the version later instead of publishing again; a rerun finds the published archive and doesn't upload it twice.

## Errors

Changed archives, identity mismatches, failed lookups, and failed uploads raise without retries. Only the [visibility check](#verify-visibility) looks again, and only while a version is missing. A later run reconciles an upload that may have been accepted; see [recovery instructions](../../RELEASING.md#verify-and-recover).
