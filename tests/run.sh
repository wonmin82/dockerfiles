#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

cd -- "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
scripts=(scripts/docker-env.sh scripts/docker-env-config.sh scripts/entrypoint.sh scripts/install-ca.sh
  scripts/install-packages.sh scripts/public-key.sh scripts/setup.sh scripts/validate-ca.sh tests/run.sh
  tests/setup-checks.sh)

missing=0
for tool in bash shellcheck shfmt hadolint actionlint awk jq python3; do
  if ! command -v "$tool" >/dev/null; then
    printf 'Missing required static validation tool: %s\n' "$tool" >&2
    missing=1
  fi
done
((missing == 0)) || exit 1

for file in .dockerignore .gitignore .github/workflows/ci.yml AGENTS.md README.md Dockerfile docker-env.conf.example \
  config/sshd.conf packages/common.txt packages/llvm.txt packages/mise.toml "${scripts[@]}"; do
  if [[ ! -f $file ]]; then
    printf 'Required repository file is missing: %s\n' "$file" >&2
    exit 1
  fi
done

printf 'Checking Bash syntax\n'
for script in "${scripts[@]}"; do
  bash -n "$script"
done

printf 'Running ShellCheck\n'
shellcheck -x "${scripts[@]}"
printf 'Checking shell formatting\n'
shfmt -i 2 -ci -d "${scripts[@]}"
printf 'Running Hadolint\n'
hadolint Dockerfile
printf 'Running actionlint\n'
actionlint -color .github/workflows/ci.yml

printf 'Checking package manifests\n'
awk '
  /^#/ || /^$/ { next }
  {
    package = $0
    placeholders = gsub(/@VERSION@/, "1", package)
    llvm = FILENAME == "packages/llvm.txt"
    if (package !~ /^[a-z0-9][a-z0-9.+-]+$/ || placeholders != llvm) {
      printf "%s:%d: invalid package or version placeholder: %s\n", FILENAME, FNR, $0
      failed = 1
    }
    if (seen[$0]++) {
      printf "%s:%d: duplicate package: %s\n", FILENAME, FNR, $0
      failed = 1
    }
    count[FILENAME]++
  }
  END {
    if (!count["packages/common.txt"] || !count["packages/llvm.txt"]) {
      print "Both package manifests must contain packages."
      failed = 1
    }
    exit failed
  }
' packages/common.txt packages/llvm.txt
# mise installs these tools. Dependencies and recommends may still bring them in.
if grep -Fxn -e bat -e btop -e eza -e fd-find -e fzf -e gh -e git-delta -e vivid -e zoxide packages/common.txt; then
  printf 'packages/common.txt must not list tools that mise installs.\n' >&2
  exit 1
fi
if ! grep -Fxq mc packages/common.txt || ! grep -Fxq perl packages/common.txt; then
  printf 'packages/common.txt must list mc and perl.\n' >&2
  exit 1
fi
# man-db and the GNU Info reader read documentation without the texinfo toolchain.
if ! grep -Fxq man-db packages/common.txt || ! grep -Fxq info packages/common.txt ||
  grep -Fxn texinfo packages/common.txt; then
  printf 'packages/common.txt must list man-db and info without texinfo.\n' >&2
  exit 1
fi

printf 'Checking the GitHub API and token policy\n'
# The build makes no GitHub REST API requests of its own, accepts no GitHub
# token, and keeps mise's default version service.
if grep -rnIi -e 'api\.github\.com' -e 'github_token' -e 'gh_token' -e 'use_versions_host' \
  Dockerfile docker-env.conf.example packages scripts; then
  printf 'The build must not query the GitHub API, use a GitHub token, or override use_versions_host.\n' >&2
  exit 1
fi

printf 'Running offline setup fixture tests\n'
bash tests/setup-checks.sh
printf 'Static validation passed\n'
