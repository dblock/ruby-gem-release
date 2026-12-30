# Trusted Publishing Setup

[Trusted Publishing](https://guides.rubygems.org/trusted-publishing/) lets the release workflow publish without a stored API key. Two Rake tasks set it up for a gem that already exists on RubyGems. For a new gem, see [New Gems](#new-gems).

The tasks come with [`install_tasks`](workflow/ruby_gem.md) and [`Tasks.install`](tasks.md).

## Tasks

```sh
bundle exec rake release:trust:add
bundle exec rake release:trust:list
```

`release:trust:add` trusts your release workflow and environment to publish the gem, unless the gem already does. `release:trust:list` prints the gem's trusted publishers. Neither task releases anything.

## Branch Rules

After it trusts the workflow, `release:trust:add` reads the rules of your release branches on GitHub with your `gh` login. If [`branch_updates:`](workflow/ruby_gem.md#releases-through-pull-requests) does not fit them, it prints whether `:pull_request` helps, and offers `:none`. With the login of an administrator, it also reads classic branch protection. If it cannot read the rules, for example without `gh`, it says so. There is no advice for a new gem, or without a [standard workflow](workflow/ruby_gem.md).

This is only advice. It never changes the setting or fails the task, and a dry run skips it. The task runs as you and not as the workflow, so it cannot tell whether the release token bypasses a rule. The first [dry run](actions/release.md#dry-run) of the workflow confirms it for rulesets, but not for classic branch protection.

## Settings

Set these as environment variables, or after the task name, as in `rake release:trust:add GEM_NAME=widget`.

| Name                  | Default                                                                                               |
| ---                   | ---                                                                                                   |
| `GEM_NAME`            | The name in the only gemspec.                                                                         |
| `REPOSITORY`          | The GitHub repository in `source_code_uri` or `homepage` of the gemspec, or else the `origin` remote. |
| `WORKFLOW`            | `release.yml`. The file that publishes, which for a reusable workflow is the called one.              |
| `ENVIRONMENT`         | `release`.                                                                                            |
| `WORKFLOW_REPOSITORY` | The reusable workflow's repository, as [below](#reusable-workflows).                                  |
| `DRY_RUN`             | `false`. With `true`, `release:trust:add` prints what it would trust and contacts nothing.            |

## Credentials

The tasks need a [RubyGems API key](https://guides.rubygems.org/api-key-scopes/) with the `configure_trusted_publishers` scope, from an account that owns the gem. Set `RUBYGEMS_API_KEY`, or save the key in `~/.config/rubygems/trusted_publishers_key`. `TOKEN_FILE` names another file.

When RubyGems asks for a one-time code, the task prompts for it. Without a terminal, set `GEM_HOST_OTP_CODE`. The tasks never print the key.

## Reusable Workflows

RubyGems matches the workflow file that publishes. For a workflow that calls this project's [reusable workflow](actions/release.md), that is `release.yml` in `dblock/ruby-gem-release`, whatever the calling file is named. That workflow runs in the `release` environment, unless its [`environment`](actions/release.md#require-approval-for-a-release) input names another. Then set `ENVIRONMENT` to the same name.

The task trusts it when a file in `.github/workflows` calls it, or when there are no workflow files yet. Otherwise it trusts your own `release.yml`, with no workflow repository. When neither exists, set `WORKFLOW` to the file that publishes, such as `publish.yml` for your own workflow with the [composite action](actions/action.md).

For another reusable workflow, set `WORKFLOW_REPOSITORY=owner/name` and `WORKFLOW` to the called file. `WORKFLOW_REPOSITORY=` means none.

## New Gems

RubyGems has no API to trust a publisher for a gem that does not exist yet. Create a [pending trusted publisher](https://rubygems.org/profile/oidc/pending_trusted_publishers) on the website, with the values that `release:trust:add DRY_RUN=true` prints. It expires after 12 hours, so release soon after. See [First Release](../README.md#4-make-a-release).

There is no `reserve` or `bootstrap` task: the first release creates the gem. See [New Packages](https://github.com/dblock/releases-as-code/blob/master/DESIGN.md#new-packages) and the RubyGems [acceptable use policy](https://rubygems.org/policies/acceptable-use).
