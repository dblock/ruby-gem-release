# Container Images

`containers:` pushes `docker save` archives that are [release assets](assets.md) to container registries, after the GitHub Release is published. The release job needs no Docker. It needs a `host:` and `assets:`, and works with the [standard](workflow/ruby_gem.md), [semantic](workflow/semantic_ruby_gem.md), and [reviewed](workflow/reviewed_ruby_gem.md) workflows. See [Container Images](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#container-images).

```ruby
require 'ruby-gem-release/assets'
require 'ruby-gem-release/container_target'

RubyGemRelease::Workflow::RubyGem.new(
  version: version,
  changelog: changelog,
  assets: RubyGemRelease::Assets.new(
    files: ['pkg/example-*.tar'],
    package_command: ['ruby', 'tasks/build_images.rb'],
    artifact_check_command: ['ruby', 'tasks/check_images.rb', '{artifact-directory}']
  ),
  containers: [
    RubyGemRelease::ContainerTarget.new(registry: 'ghcr.io', repository: 'octocat/example', images: ['example-*.tar'])
  ]
).install_tasks
```

## Settings

| Keyword                                 | Meaning                                                                                           |
| ---                                     | ---                                                                                               |
| `registry:`                             | Required registry host, with an optional port, such as `ghcr.io`.                                 |
| `repository:`                           | Required lowercase repository path, such as `octocat/example`.                                    |
| `images:`                               | Required globs over the names of the release assets to publish.                                   |
| `auth:`                                 | `:github_token` (default, only for `ghcr.io`) or `:variables`.                                    |
| `username_variable:`, `token_variable:` | With `auth: :variables`, the names of the environment variables that hold the username and token. |

List one `ContainerTarget` for each repository; the same registry and repository cannot appear twice.

## Images

Each file is a `docker save` archive of one platform's image, or an OCI layout that keeps `manifest.json`, optionally gzipped. For example, `docker buildx build --platform linux/arm64 --output type=docker,dest=pkg/example-arm64.tar .` writes one. All matching files make one multi-platform index with one entry per platform, and two files for the same platform fail. Compressed layers are pushed as they are and other layers are gzipped. zstd layers are not supported. A file or an unpacked layer is limited to 2 GiB.

Images are pushed from the release assets and never rebuilt. A new Actions attempt builds the assets again, and `docker save` output usually differs between builds. A published version is only reused when the images are the same, so build with `SOURCE_DATE_EPOCH` and BuildKit's `rewrite-timestamp=true`, or build them in an earlier job, [download](download.md) them, and re-run only the failed job. Once any registry holds a version, do not delete its asset from the GitHub Release to force a rebuild: the registry would keep refusing the new image.

## Tags

A stable version, such as `1.2.3`, is tagged `1.2.3`, `1.2`, and `latest`. `1.2` and `latest` never move to an older version, so a release of an older line leaves them alone. A published version tag is never replaced: publication fails if it holds other images, and keeps it if it holds the same ones. A version with a suffix, such as `1.2.0.rc1`, and a [channel build](workflow/ruby_gem.md#prerelease-channels) take no tags and publish no image.

## Registries

Docker Hub is `registry-1.docker.io`, not `docker.io`. The first push to `ghcr.io` creates the package; then link it to the repository and set its visibility in the package settings. If the first prerequisite check fails because `ghcr.io` refuses to list a package that does not exist yet, push one image to create it. Proxy environment variables are ignored.

## Authentication

With `:github_token`, the default, the library logs in as `GITHUB_ACTOR` with `GH_TOKEN`, or else `GITHUB_TOKEN`. It is only for `ghcr.io`: any other `registry:`, including one with a port, must set `auth: :variables`, or the Rakefile fails to load. The token also goes to the HTTPS token realm that `ghcr.io` names when it asks for a login. The [reusable workflow](actions/release.md) and the [composite action](actions/action.md) already pass the token, and for `ghcr.io` the job needs `packages: write`:

```yaml
permissions:
  actions: read
  contents: write
  id-token: write
  packages: write
```

For other registries, name two environment variables and set them in the `env:` of your release job, so that every release step sees them. This needs the [composite action](actions/action.md): a reusable workflow does not receive the caller's `env`.

```yaml
jobs:
  release:
    env:
      REGISTRY_USERNAME: ${{ vars.REGISTRY_USERNAME }}
      REGISTRY_TOKEN: ${{ secrets.REGISTRY_TOKEN }}
```

```ruby
RubyGemRelease::ContainerTarget.new(
  registry: 'registry.example.com', repository: 'example/app', images: ['app-*.tar'],
  auth: :variables, username_variable: 'REGISTRY_USERNAME', token_variable: 'REGISTRY_TOKEN'
)
```

Credentials go only to the registry and the HTTPS token service it names, and are kept out of errors. Redirects are not followed, and requests are not retried. A redirected blob lookup counts as present.

## Order and Checks

1. The [prerequisite checks](actions/release.md#release-prerequisites), also in a [dry run](actions/release.md#dry-run), log in and list each repository's tags. Nothing is built yet, so they can only report that the version is already there.
2. The `check_containers` stage runs after the assets are built and before the tag. It reads every image, and for a stable version fails if the version tag holds other images. Publication checks again before it uploads.
3. The `publish_containers` stage runs after `host`.

With [`attestations`](actions/release.md#build-provenance), the index digest of each image is attested before anything is published. A [generated SBOM](assets.md#images-in-a-generated-sbom) lists the images and the packages of their operating systems. `check_containers` and the attestation read the same retained files, and publication fails if they changed.

Registries are independent. A failure in one does not stop the others, and the error names each one that failed. A rerun publishes only what a registry lacks. The gem and the GitHub Release are already published when a registry fails.

## Testing

The [local release helpers](testing.md) replace the gem registry and hosting, not container registries. Leave `containers:` out of the configuration that specs run, or the specs contact your registry.
