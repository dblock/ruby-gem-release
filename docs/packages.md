# Packages

A package builds and checks the `.gem` archives that [publishers](publisher.md) and [GitHub Releases](release_host/github.md) publish. It never contacts a registry. Commands use argument arrays, not a shell. Build failures, version mismatches, and changed archives raise.

```ruby
require 'ruby-gem-release/package/ruby_gem'

package = RubyGemRelease::Package::RubyGem.new(gemspec: 'example.gemspec')
```

Pass it as the workflow's `package:`.

## Gem Options

- `gemspec:` defaults to `GEMSPEC_PATH`, or the only gemspec in the root. None or several raise. `gemspec` returns the absolute path.
- `directory:` is where build output goes. It defaults to a nonempty `RELEASE_DATA_DIR` or a new temporary directory, and `directory` returns it. Keep it outside the working tree.
- `audit:` checks the archive contents. See [Content Audit](#content-audit).

## Methods

| Method              | Does                                                                                                                                                         |
| ---                 | ---                                                                                                                                                          |
| `version`           | Reads the gemspec version in a new Ruby process, so it sees callback edits.                                                                                  |
| `build!(release)`   | Builds the gem, checks its version, writes `release.json` (name, version, platform, checksum), and returns the path.                                         |
| `built?(release)`   | Checks existing output without building.                                                                                                                     |
| `artifact(release)` | Checks the archive against the manifest and returns `NAME-VERSION.gem`, or `NAME-VERSION-PLATFORM.gem` for other platforms. These exact bytes are published. |

During the build, the gemspec can read the released version from `RGR_RELEASE_VERSION`. A release that [tags the source commit](workflow/ruby_gem.md#tag-the-source-commit) needs that. `version` never sets the variable.

In your own callbacks, call `build!` after the release commit and before tagging. `Git#tag!` raises if the build changed the checkout. Older manifests without a platform work only for ruby-platform gems.

Builds are reproducible. `SOURCE_DATE_EPOCH` sets the gemspec date and archive timestamps. Workflow capture always sets it to the committer time of the source commit. Outside a workflow and without a value, RubyGems uses `1980-01-02T00:00:00Z`. To rebuild a release, use the same source commit, toolchains, generated files, gemspec, and signing inputs.

## Content Audit

List the expected files yourself, not from the gemspec:

```ruby
require 'ruby-gem-release/package/content_audit'
require 'ruby-gem-release/package/ruby_gem'

audit = RubyGemRelease::Package::ContentAudit.new(
  expected_files: -> { ['LICENSE.txt', 'lib/example.rb', 'lib/example.jar'] },
  generated: ['lib/example.jar'],
  source: 'HEAD'
)
package = RubyGemRelease::Package::RubyGem.new(audit: audit)
```

The audit runs on every build and archive read.

- `expected_files:` must match the archive exactly. Paths must be safe and unique, and entries must be regular files.
- Files not in `generated:` must match their Git version byte for byte.
- `source:` defaults to `'HEAD'` and is resolved on each check. Pass a commit SHA to audit an archive kept from an earlier checkout.
- `root:` is the Git checkout, by default the current directory.

Generated files, including [downloaded](download.md#files-in-the-gem) ones, must be in both `expected_files:` and `generated:`. Test their bytes with your own checks. Never derive the expected list from the archive.

## Several Gems

`Package::Collection` releases several gems together, such as ruby and Java builds of one version. `Package::Prebuilt` wraps an archive that is already built:

```ruby
require 'ruby-gem-release/package/collection'
require 'ruby-gem-release/package/prebuilt'

packages = RubyGemRelease::Package::Collection.new(
  packages: [
    RubyGemRelease::Package::Prebuilt.new(path: '/retained/example-1.2.3.gem',
                                          sha256: ruby_digest, name: 'example', version: '1.2.3'),
    RubyGemRelease::Package::Prebuilt.new(path: '/retained/example-1.2.3-java.gem',
                                          sha256: java_digest, name: 'example', version: '1.2.3', platform: 'java')
  ]
)
```

`packages:` must be nonempty. Members share one version and have unique gem identities and filenames. Build each in its own directory. Use the collection as the workflow's `package:`.

A prebuilt package checks its SHA-256, name, version, platform, filename, and optional `audit:` on every use. The archive need exist only then, so a [download](download.md#prebuilt-platform-gems) can provide it during the release. Until then `built?` is false. `build!` only checks. Pass the reviewed digest from the original build, never one computed from an unknown file.

Or load the `release.json` of an original `Package::RubyGem` build:

```ruby
package = RubyGemRelease::Package::Prebuilt.from_manifest(
  manifest: '/retained/java/release.json',
  name: 'example',
  version: '1.2.3',
  platform: 'java',
  audit: audit
)
```

The manifest must match the given identity, and the archive must sit beside it under its standard filename. `platform:` defaults to `ruby` and `audit:` is optional. Use only a trusted original manifest.

RubyGems checks every archive and registry entry before the first upload, and raises if a published gem has different bytes. Uploads are not atomic; a rerun uploads only the missing ones. GitHub Releases get every archive.

`artifacts(release)` returns the checked paths and `packages` the frozen members. A collection has no single `artifact` or `gemspec`. A custom publisher must check and publish every member.
