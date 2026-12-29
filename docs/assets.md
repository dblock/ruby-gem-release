# `RubyGemRelease::Assets`

Attaches files that your project builds, such as installers, archives, or checksums, to the GitHub Release next to the gem. Pass an `Assets` object as `assets:` to [`Workflow::RubyGem`](workflow/ruby_gem.md), [`Workflow::SemanticRubyGem`](workflow/semantic_ruby_gem.md), or [`Workflow::ReviewedRubyGem`](workflow/reviewed_ruby_gem.md):

```ruby
require 'ruby-gem-release/workflow/ruby_gem'
require 'ruby-gem-release/assets'

RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  assets: RubyGemRelease::Assets.new(
    files: ['pkg/assets/*'],
    package_command: ['bundle', 'exec', 'rake', 'assets:package'],
    artifact_check_command: ['bundle', 'exec', 'rake', 'assets:check', 'DIR={artifact-directory}']
  )
).install_tasks
```

Your project selects, builds, and checks the files. See [Release Assets](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#release-assets).

## Settings

| Keyword                   | Meaning                                                                                     |
| ---                       | ---                                                                                         |
| `files:`                  | Required repository-relative globs that select the files to attach.                         |
| `package_command:`        | Trusted command that builds the files, as an array of arguments. Optional with `download:`. |
| `artifact_check_command:` | Required trusted command that checks the retained copies, as an array of arguments.         |

`directory:` sets the release data directory and defaults to `RELEASE_DATA_DIR`, like [`Package::RubyGem`](packages.md#gem-options); pass `directory: provider.directory` with a custom execution provider. The inventory takes its name from the first package archive, so a custom package must produce gem files.

Commands are argument arrays, not shell strings; they run without a shell from the repository root. Wrap a pipeline in `['bash', '-c', '...']` if you need one.

## Order

The `build_assets` [lifecycle stage](workflow/hooks.md) runs after the release commit and the gem build, before the tag, in both preservation and publication:

1. `package_command` runs on the exact commit that will be tagged, after any [downloads](download.md). It receives `SOURCE_DATE_EPOCH`, the time of the source commit after capture, so it can build reproducibly.
2. Each glob in `files:` must match at least one regular file. Matches under `.git` and directories are skipped. Symbolic links, and files reached through one, fail. File names must use only letters, digits, `.`, `_`, `+`, and `-`, starting with a letter or digit, so GitHub keeps them unchanged. They must be distinct and must not collide with the gem file names, `release.gem`, `release.json`, `release.bundle`, or the inventory.
3. The files are copied unchanged to `release-assets/` in the release data directory (`RUNNER_TEMP` on Actions), next to an inventory named `NAME-VERSION.assets.json`. It lists the gem name, version, release commit, and each file's name, size, and SHA-256. The inventory is attached too.
4. `artifact_check_command` runs against the retained copies, not your build output. Afterwards their checksums are verified again, so a check that changes them fails.

Neither command may leave changes in the working tree; write outputs to ignored paths, such as `pkg/`. A failure in any step stops the release before tagging and before anything is published.

## Check Command Values

These placeholders are replaced in `artifact_check_command` arguments, and the same values are set as environment variables for both commands:

| Placeholder            | Environment           | Value                                 |
| ---                    | ---                   | ---                                   |
| `{artifact-directory}` | `RGR_ASSET_DIRECTORY` | Absolute path of the retained copies. |
| `{release-version}`    | `RGR_RELEASE_VERSION` | Version being released.               |
| `{release-commit}`     | `RGR_RELEASE_COMMIT`  | Commit that will be tagged.           |

Placeholders are replaced in `package_command` arguments as well. Command output streams to the job log.

If your gemspec reads `RGR_RELEASE_VERSION` to [tag the source commit](workflow/ruby_gem.md#tag-the-source-commit), unset the variable for each Ruby command, for example with `env -u RGR_RELEASE_VERSION ruby script/package.rb {release-version}`. The release runs with Bundler, so any Ruby command loads it, and it would write the version to `Gemfile.lock`.

## Retries and Preservation

Publication runs the stage again in a new process. When the retained inventory matches the release version, gem name, and current commit, the files are reused without running `package_command`, and `artifact_check_command` checks them again. Retained files from another commit, a changed file, or a nonempty `release-assets/` directory without an inventory fail; remove the directory to rebuild. A failed copy leaves no partial directory. A new Actions attempt runs on a new runner and builds again, so make `package_command` reproducible: a rebuilt asset that differs from one already hosted stops the release.

The workflow and composite action preserve `release-assets/` in the recovery artifact with the gem and bundle; see [Recovery Artifacts](actions/release.md#recovery-artifacts).

## SBOM

`sbom` publishes one software bill of materials with the release. The library generates it, or your build writes it. Set it in [`rgr.json`](configuration.md), or as a workflow keyword in the `Rakefile`.

- A missing or invalid SBOM stops the release before anything is published. A dry run finds it too.
- It is attached to the GitHub Release, so `host:` and the `github` destination are required. A hosted SBOM is never replaced.
- It has at most 16 MiB.
- A [channel build](workflow/ruby_gem.md#prerelease-channels) publishes a gem, so it needs the SBOM too. A channel that publishes only to RubyGems keeps and signs it, but attaches it nowhere.
- To sign it, set [`attestations: sbom`](actions/release.md#sbom-attestation).

The release publishes the copy that it retained first. A rerun on a new runner makes the SBOM again, and stops if it differs from the hosted one.

### Generated SBOM

One line is enough:

```json
{ "sbom": { "generate": "cyclonedx" } }
```

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  sbom: { generate: :cyclonedx }
).install_tasks
```

The library then lists the gem and its dependencies with [`bundler-sbom`](https://github.com/hsbt/bundler-sbom), which is installed with it, and attaches `sbom.cdx.json` to the GitHub Release. Your checkout does not change.

- It describes the gem that was built, at the release version. The list has the gems that it needs at run time, directly or not, but no development dependencies.
- For [container images](containers.md), it also lists each image and the packages of its operating system. See [Images in a Generated SBOM](#images-in-a-generated-sbom).
- For other `assets:`, it lists the gem and its dependencies. If the files hold more than that, [include files of your own](#include-your-own-files).
- Without the `rubygems` destination, the gem has a name and version but no package URL. Its package URL would mean the gem with that name on RubyGems, which can be another one.
- The versions come from the lockfile in the checkout: the one of the Gemfile that Bundler uses, or else `Gemfile.lock` or `gems.locked`. Without a lockfile, or when it does not have what the gem needs, the release stops. `bundle install` writes one in the release job.
- The same commit, lockfile, and `bundler-sbom` version give the same SBOM. With container images, this needs image files that are the same too, because the SBOM has their digests. [Included files](#include-your-own-files) must list the same components. [Commit the lockfile](#committed-lockfile) if you can. Without a committed one, a rerun can find newer dependencies, and then stops because the hosted SBOM differs.
- Gems [released together](packages.md) share one SBOM, which starts from the first gem.
- Its time is `SOURCE_DATE_EPOCH`, the time of the commit that the release starts from.
- With `assets:`, it is one of the assets and is listed in the inventory. An asset of your own with the name `sbom.cdx.json` stops the release.

It does not cover everything:

- It lists the versions that your lockfile has. Someone who installs your gem can get others that its version ranges allow.
- It does not list Ruby, system libraries, or code that you copied into the gem.
- It does not say where a gem comes from, such as a private gem server or a Git repository. URLs in the lockfile, which can hold credentials, are never copied.
- Package URLs name no platform. A gem with variants for several platforms is one entry, with the dependencies of all the variants.
- It has the licenses of your gem, but not those of its dependencies. The lockfile does not have them, and the installed gems differ between machines.

#### Images in a Generated SBOM

The library reads the packages from the image files, without Docker, a scanner, or a network connection.

| Image                                                           | Listed                                                                                                                                  |
| ---                                                             | ---                                                                                                                                     |
| Alpine, Debian, Ubuntu, and others with an apk or dpkg database | The image in each repository, its operating system, and every installed package.                                                        |
| `FROM scratch`                                                  | The image in each repository.                                                                                                           |
| Fedora, Red Hat, and other systems without apk or dpkg          | The release stops before anything is published, because the library cannot read their packages. Publish an SBOM that your build writes. |

It does not find programs, libraries, or npm packages that a `Dockerfile` copies or downloads into the image. An image without an `os-release` file and a package database, such as `busybox`, counts as `FROM scratch`. If your images hold such files, [include a list of them](#include-your-own-files).

A prerelease or a channel build pushes no images, but its SBOM lists the image files that are attached to the GitHub Release. Those images have no package URL, because no registry has them.

A damaged image or package database stops the release, and so does a database that a link leads away from its usual place. One package file can hold at most 64 MiB, and all of those in an image at most 256 MiB.

#### Include Your Own Files

The library does not find everything that a release can hold, such as the npm packages of a web application, or a C library that is compiled into an extension. List them in CycloneDX files, and the library adds them to the SBOM that it generates:

```json
{ "sbom": { "generate": "cyclonedx", "include": ["build/*.cdx.json", "sbom/linked.cdx.json"] } }
```

In the `Rakefile`, it is `sbom: { generate: :cyclonedx, include: ['build/*.cdx.json'] }`. A tool can write such a file, for example npm, here for the application in `portal/`:

```ruby
workflow.before(:build_assets) do
  mkdir_p 'build'
  sh 'cd portal && npm sbom --sbom-format cyclonedx --omit dev --package-lock-only > ../build/portal.cdx.json'
end
```

The `package.json` needs a `version`, such as `0.0.0`. Without one, npm fails with `EINVALIDPURLTYPE`.

You can also write one yourself and commit it:

```json
{
  "bomFormat": "CycloneDX",
  "specVersion": "1.6",
  "components": [{ "type": "library", "name": "musl", "version": "1.2.5" }]
}
```

Write a file that is not committed to an ignored path, with `package_command` or a `before(:build_assets)` hook.

- Each entry is a path or a glob, relative to the repository. `*` and `?` match inside one path segment, and `**` as a whole segment matches any number of them. `[abc]`, `[a-z]`, `[!a]`, and `{a,b}` work too. Letter case counts, wildcards match hidden files, and nothing in `.git` matches. An entry that equals a file name is that file, even with such characters.
- An entry that matches no file or a symbolic link stops the release. No two files can have the same name.
- Each file is CycloneDX JSON of a version from 1.4 to 1.6, of at most 16 MiB. Many tools write another version unless you ask for 1.6, for example with `syft scan dir:. -o cyclonedx-json@1.6` or `cdxgen --spec-version 1.6`. A missing or invalid file stops the release before anything is published, also in a dry run.
- The library takes the components and their dependencies, with the component that the file describes. It leaves out the annotations and the other metadata, such as the serial number, time, and tools, so a tool that changes them with each run still gives the same SBOM. npm names the application after its directory, so keep that name the same.
- It also leaves out the `evidence` and `signature` of a component, and user names and passwords in URLs. If a password in a URL has a character such as `/` or `#` that is not percent-encoded, nothing says where it ends, so the release stops. Everything else is published, so check the file for tokens in URL queries and for paths of your machine.
- A package that npm marks as private, because its `package.json` has `"private": true`, keeps its name and version but not its package URL. That URL would mean the package with the same name in the npm registry, which can be another one. With `--package-lock-only`, npm does not mark a private package that you install from a tarball. A file that lists the same name and version both as a private and as a public package is an error. Rename the private one.
- Each `bom-ref` gets the name of its file in front, such as `portal.cdx.json#ms@2.1.3`, so files cannot conflict. A component that the library also finds itself is then listed twice.
- A file with anything else, such as `services`, `vulnerabilities`, `compositions`, or components with `cryptoProperties`, is an error, because the library would have to leave it out. A component field that CycloneDX does not have is an error too, and so are two components that have the same `bom-ref` and differ.

#### Committed Lockfile

A committed `Gemfile.lock` also holds the version of your own gem. When the release changes that version, Bundler stops the next step until the lockfile has it too. Update it in hooks, so that it is part of the release commit and of the next development commit:

```ruby
%i[prepare next].each do |stage|
  workflow.after(stage) { Bundler.with_original_env { sh 'bundle lock --local' } }
end
```

A [reviewed release](workflow/reviewed_ruby_gem.md) needs no hook, since its version changes in a pull request. Update the lockfile there.

### SBOM of Your Build

Set `sbom` to the path of the file that your build writes:

```json
{ "sbom": "pkg/example.spdx.json" }
```

```ruby
RubyGemRelease::Workflow::RubyGem.new(
  version: RubyGemRelease::Version::RubyConstant.new(path: 'lib/example/version.rb', constant: 'VERSION'),
  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
  sbom: 'pkg/example.spdx.json'
).before(:build_assets) { sh 'script/sbom pkg/example.spdx.json' }.install_tasks
```

- It is SPDX 2 JSON, with `spdxVersion` and `SPDXID`, or CycloneDX JSON, with `bomFormat`, `serialNumber`, and `specVersion`. It is a regular file inside the repository. Its name follows the rules for asset names.
- With `assets:`, it is one of the assets and is listed in the inventory. If `files:` selects it as well, it is attached once. Without `assets:`, it is attached alone, without an inventory.

Write it on the release commit, with `package_command` or a `before(:build_assets)` hook, to an ignored path. `prepare-artifacts-command` runs before the release commit, so an SBOM from there describes the source commit and may name another version. The library does not compare the SBOM with the release.

A later step can write the file again without changing what is published. Make the build reproducible for reruns: take timestamps from `SOURCE_DATE_EPOCH`, which is the same in a rerun, and use a fixed SPDX `documentNamespace` or CycloneDX `serialNumber` for each version.

A custom `assets:` object must accept `sbom:` in `build!` when an SBOM is configured, and return the retained copy from `artifacts`. If `sbom.generated?`, there is no file to copy: write it with `sbom.write!(directory, files)`, where `files` are the paths of the retained assets.

## Release Host

The default [`ReleaseHost::GitHub`](release_host/github.md#publish) attaches the retained files and the inventory after verifying them again. On a retry, a hosted asset with the same SHA-256 is reused, and a missing one is uploaded. A hosted asset with the same name and different content is never replaced: publication stops with an error. Custom hosting objects receive the `Assets` object as `assets:` in `publish!(release, package:, assets:)` only when assets or an SBOM are configured; call `assets.artifacts(release)` for the verified paths.
