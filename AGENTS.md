# AGENTS.md

## Project rules

- Maintain one Dockerfile for supported Ubuntu releases and architectures and one Bash management CLI. Keep host scripts portable to macOS Bash 3.2 and independent of the working directory.
- Use `docker-env.sh <target> <command> [options]` with independent Colima and Docker lifecycles. Manage only the reserved `dockerfiles` Colima profile on macOS, only on an explicit user command. Default to its `colima-dockerfiles` Docker context on macOS and keep the existing Docker CLI connection on Linux. Honor explicit Docker contexts and protect other profiles, Engines, and the active context.
- Bootstrap aptitude with apt-get. Use aptitude with recommends, a separate download-only phase, a separate install phase, and layer-local cleanup. Preserve unminimize, documentation, Boost, GNU Fortran, and the full official stable LLVM package set. Use Ubuntu's Git. Do not add PPAs or project-defined retries.
- Resolve the latest dotfiles main revision per build, install that exact revision, and keep expensive system layers cacheable across dotfiles updates. Leave optional runtime and plugin management to their respective tools.
- Use public-key SSH with per-container host keys and explicit agent forwarding. Never copy credentials or mount agent sockets. Keep workspaces opt-in and operate only on verified managed Docker resources in the selected Engine.
- Treat the build-time username, UID, and GID as environment selectors. Default to `developer:developer` with IDs `1000:1000`. Validate names and collisions, derive the home and runtime account from the selected name, and verify the user label for all managed resources. Require a rebuild and recreation for resources from before the user label.

## Validation and host preservation

- Use only tools already available on the host. Do not install, update, remove, download and execute tools, or change host system, shell, Git, SSH, Docker, or Colima settings. Temporary environments are subject to the same rules.
- Run static validation only. Do not pull or build images, create or run containers, run installers or SSH tests, or manage Docker builders or VMs for validation.
- Use `./tests/run.sh` when all validators are available. Otherwise run the available static checks individually and use the GitHub-hosted workflow for the full suite. The workflow may prepare tools on its ephemeral runner. Keep the shared script strict, offline, and read-only.
- Review the full diff for correctness, regressions, credential protection, resource ownership, and data loss before publishing. Fix defects within scope. Report actual checks against the tested revision, including missing tools, latest CI, and runtime/platform limitations.

## Git and documentation

- Preserve existing work. Start requested development from the latest `origin/main` on a separate branch. Continue the source branch when updating an existing PR. Default to `codex/` unless a branch is specified. Do not push directly to main or rewrite published history without explicit authorization.
- Make focused commits. Use English `type(scope): imperative summary` subjects and bodies with Motivation, Changes, and Validation headings. Add Impact and Follow-up when relevant. Stage intended files and review the staged diff. For an authorized PR merge commit, use `merge(scope): summary (#PR_NUMBER)` and the same body structure.
- Target `main` in PRs unless directed otherwise. Use an English title and Summary, Changes, and Validation sections with relevant compatibility, issue links, evidence, and limitations. Review the latest head and CI, and keep the description current. PR creation does not authorize merging, issue closure, or branch deletion.
- Write new comments, documentation, commits, and PRs in English. Reply in the user's language. Keep README commands and examples aligned with CLI behavior.
