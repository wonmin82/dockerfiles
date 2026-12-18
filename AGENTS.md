# AGENTS.md

## Project rules

- Maintain one Dockerfile for supported Ubuntu releases and architectures and one Bash management CLI. Keep host scripts portable to macOS Bash 3.2 and independent of the working directory.
- Use `docker-env.sh <target> <command> [options]` with independent Colima and Docker lifecycles. Manage only the reserved `dockerfiles` Colima profile on macOS, only on an explicit user command. Default to its `colima-dockerfiles` Docker context on macOS and keep the existing Docker CLI connection on Linux. Honor explicit Docker contexts and protect other profiles, Engines, and the active context.
- Treat personal configuration files as data. Validate the entire selected file before resource operations, give explicit CLI options precedence, and preserve existing lifecycle, data, and credential protections.
- Bootstrap aptitude with apt-get. Use aptitude with recommends, a separate download-only phase, a separate install phase, and layer-local cleanup. Preserve unminimize, documentation, Boost, GNU Fortran, and the full official stable LLVM package set. Use Ubuntu's Git. Do not add PPAs or project-defined retries.
- Install only mise in its cached system layer, through its official signed installer and as root-owned `/usr/local/bin/mise`. Retrieve the release key from the documented keyserver at build time and pin only its full fingerprint. Authenticate the installer and the installed binary's release digest with machine-readable GPG status in a temporary GnuPG home. Keep the installer's release selection, maturation, and checksum policy and keep versions and digests out of the source. Accept no GitHub tokens, and fail on key, download, signature, installer, or digest errors without retries, bypasses, or older-release fallbacks.
- Preserve system Python and its APT packages. Install every SDK and CLI tool in the single mise manifest as the selected development user before the dotfiles layer. Use official registry short names, leave backend selection to mise, and verify installed results instead of backends. Generate and keep the global lockfile without locked mode. Delegate artifact integrity for every managed tool to mise and its selected backends: keep the native verification settings, propagate lock and install failures, and add no project-required checksums, signatures, attestations, lockfile fields, or per-tool exceptions. Do not present a local lockfile hash as publisher authentication. Keep mise's default version service and pass no GitHub tokens. Verify each request's installed resolution, Python's default and secondary versions, and the Rust stable channel. Keep automatic installation disabled and verify the global mise config, lockfile, and tool selection after dotfiles installation.
- Resolve the latest dotfiles main revision per build and install that exact revision. Keep system, CLI tool, and SDK layers cacheable across dotfiles updates. Leave optional runtime and plugin management to their respective tools, and leave shell activation and the manual, Info, and completion paths of mise tools to dotfiles.
- Keep custom CAs opt-in. Validate the same private snapshot before each managed CA build and pass it only as a BuildKit secret keyed by its raw SHA-256. Register it after prerequisites and before LLVM, preserve public roots and all verification, and keep CA metadata informational. Apply only fixed conditional CA settings and preserve host trust, resource names, and lifecycle protections.
- Use public-key SSH with per-container host keys and explicit agent forwarding. Never copy credentials or mount agent sockets. Keep workspaces opt-in and operate only on verified managed Docker resources in the selected Engine.
- Treat the build-time username, UID, and GID as environment selectors. Default to `developer:developer` with IDs `1000:1000`. Validate names and collisions, derive the home and runtime account from the selected name, and verify the user label for all managed resources. Require a rebuild and recreation for resources from before the user label.

## Validation and host preservation

- Use only tools already available on the host. Do not install, update, remove, download and execute tools, or change host system, shell, Git, SSH, Docker, or Colima settings. Temporary environments are subject to the same rules.
- Run static validation only. Do not pull or build images, create or run containers, run installers or SSH tests, or manage Docker builders or VMs for validation.
- Use `./tests/run.sh` when all validators are available. Otherwise run the available static checks individually and use the GitHub-hosted workflow for the full suite. The workflow may prepare tools on its ephemeral runner. Keep the shared script strict, offline, and read-only.
- Review the full diff for correctness, regressions, credential protection, resource ownership, and data loss before publishing. Fix defects within scope. Report actual checks against the tested revision, including missing tools, latest CI, and runtime/platform limitations.

## Git workflow

- Before editing, check the repository root, branch, staged and unstaged changes, untracked files, and worktrees. Preserve existing user work. Fetch and branch from the latest remote target for independent development. Use separate branches for logically independent changes and separate PRs when PR creation is authorized. The default target is `main`. Direct commits or pushes to `main` require explicit authorization.
- Name new work branches `codex/<issue-number>-<short-description>` when there is a related issue and `codex/<short-description>` otherwise. Use concise, specific English kebab-case with lowercase letters, digits, and hyphens. A commit type, date, and username are optional. Examples include `codex/3-standardize-git-conventions`, `codex/10-improve-container-lifecycle`, and `codex/update-documentation`.
- Honor explicitly requested branch names and keep the existing branch when updating a PR or resuming work. Apply the naming convention only to new branches and the separation rule only to new work. Plans, explanations, inspection, and read-only reviews do not require new branches.
- In read-only reviews, inspect the available target and report synchronization needs. Editing product or documentation files, changing an existing worktree, committing, rewriting history, rebasing, pushing, changing PRs, and posting reviews require authorization beyond a review request.

### Rebase and history protection

For authorized PR updates or merge preparation, verify the actual head and target repositories and branches, fetch their refs, and record the reviewed remote head SHA. Before rewriting, confirm that all reviewed remote changes are included or intentionally preserved. A matching lease only verifies the expected remote SHA.

Rebase onto the latest target when synchronization is needed. Skip the rebase if the target is already included, and do not merge the target into the work branch as a substitute. Preserve commit order and messages, check for already integrated commits, omissions, and unintended changes, and reassess validation against the resulting diff. Resolve conflicts within scope and report material decisions that exceed it.

Rewriting published history requires explicit authorization. Use the verified PR head remote and the reviewed pre-rewrite SHA:

```bash
git push \
    --force-with-lease="refs/heads/${branch}:${expected_remote_sha}" \
    "$head_remote" "HEAD:refs/heads/${branch}"
```

Never use unconditional `--force` or publish an incomplete rebase. If the lease fails, inspect and reconcile remote changes before retrying. Refreshing the SHA alone is insufficient. Do not amend, squash, reorder, or rewrite existing commits outside the authorized scope or retrofit these conventions to past commits.

## Commit messages

Give every newly authored commit, including small fixes and documentation changes, an English subject and structured body. Use `type(scope): imperative summary` or `type: imperative summary`. Include scope when it helps describe the change, including for merge commits. Write a specific single-line subject in the imperative, preferably lowercase after the prefix, without a final period. Aim for 50 display columns and review subjects over 72 for concision. Count the entire subject, including type, scope, punctuation, spaces, and any PR number. Both thresholds are readability guidelines. Keep the meaning intact.

Choose the type by purpose, including for Dockerfile changes:

- `feat` adds functionality, `fix` corrects bugs, `refactor` improves structure without intentional behavior changes, and `perf` improves performance.
- `docs` changes documentation, `test` adds or changes tests, and `style` changes code formatting only.
- `build` changes the build system or packaging, `chore` covers maintenance, and `ci` changes continuous integration.
- `revert` reverses previous changes, and `merge` is reserved for actual merge commits.

```text
type(scope): imperative summary

## Motivation

- Reason for the change.

## Changes

- Significant changes and their observable effects.

## Validation

- Commands run and results, plus skipped checks and reasons.

## Impact and Follow-up

- Relevant compatibility, migration, operational effects, or remaining work.
```

The first three sections are required. Include `Impact and Follow-up` when relevant, along with significant dependency version changes. One bullet per section can suffice for a small change. Describe the final staged changes and their effects. Omit filename-only inventories, conversation history, discarded approaches, and unrelated work. For a revert, identify the reverted commit and explain why. Use neutral references such as `Refs #3` unless issue closure is authorized and resolution criteria are met.

Separate the subject from the body and each heading from its content with a blank line. Use one physical line per paragraph or bullet except where structure requires otherwise, such as code blocks or nested lists. Keep URLs, paths, commands, and identifiers intact. Avoid decorative separators and repetition. The body has no fixed column limit.

Keep one logical purpose per commit. Stage only intended files explicitly and review `git diff --cached`. Exclude unrelated changes, secrets, personal paths, user data, and temporary files. Write the message in a UTF-8 temporary text file with real newlines and keep it out of the commit. Use `git commit -F "$commit_message_file"`, then inspect `git log -1 --format=full` to verify the saved subject, body, line breaks, and issue references.

## Pull requests

Use an English title and `Summary`, `Changes`, and `Validation` sections. Review the full target-relative diff and keep the title and body aligned with the overall purpose and effects. Summarize the changes without concatenating commit messages. Include relevant issue references, compatibility details, actual evidence, skipped checks and reasons, and limitations. Check CI for the latest PR head. Closing keywords and associations require authorized closure and a resolved issue.

Merge only on explicit request. Branch deletion and issue closure need separate authorization. Before updating a PR, pushing, submitting an authorized review that could trigger a merge, or merging, check auto-merge, merge queues, automatic branch deletion, issue-closing associations, and closing keywords in the PR description and in existing and proposed commit messages, including merge and squash messages. Treat neutral issue references as informational.

If automation state or effects cannot be verified or would exceed authorization, pause and report the limitation. Proceed only with a verified, authorized alternative. Changes to repository or automation settings require authorization.

Default to a merge commit that preserves individual commits and their messages. Squash merge and GitHub rebase merge each require an explicit request and must be allowed by the repository. Use the ordinary message format for squash merges and preserve individual messages for rebase merges. Rebasing a work branch onto the target is a separate operation from GitHub rebase merge.

For a PR merge commit, use `merge(scope): imperative summary (#PR_NUMBER)` or `merge: imperative summary (#PR_NUMBER)` and the same body structure as an ordinary commit. The PR number is required only for PR merges. Summarize the reviewed integration in a custom message and report only validation and CI observed before the merge. Avoid concatenating individual messages or using GitHub's unchanged default message.

Before merging, verify that the PR is out of draft, includes the latest target as required, can merge without conflicts, and has all required checks and approvals for the latest head. Resolve merge blockers, review the title, body, and diff, and verify authorized automation effects and the merge message. Record the reviewed head and target SHAs and recheck both immediately before merging. If either changes, reassess the diff, synchronization, validation, and approvals.

Pass the custom title and body explicitly and guard the reviewed head. For example, in the verified target repository:

```bash
gh pr merge "$pr_number" --merge \
    --match-head-commit "$head_sha" \
    --subject "$merge_subject" --body-file "$merge_body_file"
```

`merge_body_file` contains only the body. The head guard does not pin the target SHA. Respect server protections, required checks, and merge queues. If the server prevents the required method or message, use an authorized alternative or report the limitation. After merging, verify the integration, resulting commit SHA or SHAs, messages, merge parents when applicable, target branch CI, and any authorized cleanup effects.

## Documentation

Write new comments and documentation in English. Reply in the user's language. Keep README commands and examples aligned with CLI behavior.
