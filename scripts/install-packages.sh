#!/usr/bin/env bash
# Runs only in image build layers.
set -euo pipefail
export LC_ALL=C

die() {
  printf 'install-packages: %s\n' "$*" >&2
  exit 1
}

assert_installed() {
  local package status
  for package in "$@"; do
    status=$(dpkg-query -W -f='${db:Status-Status}' "$package") ||
      die "Package is missing after installation: $package"
    [[ $status == installed ]] || die "Package is not fully installed: $package ($status)"
  done
}

refresh_indexes() {
  local output result=0
  rm -rf /var/lib/apt/lists/*
  output=$(aptitude -o APT::Update::Error-Mode=any update 2>&1) || result=$?
  printf '%s\n' "$output"
  # Aptitude can report APT fetch errors as warnings despite a successful exit.
  if ((result != 0)) || [[ $output =~ (^|$'\n')[WE]: ]]; then
    die 'Unable to refresh all APT indexes.'
  fi
}

aptitude_install() {
  local plan package
  local -a command=(aptitude -y --with-recommends --safe-resolver --allow-new-installs
    -o Aptitude::Delete-Unused=false)
  local -a names=()
  # The safe solver preserves selections, which can already include removals.
  # Reject any such plan before downloading or changing the image.
  plan=$("${command[@]}" --simulate install "$@") || die 'APT dependency resolution failed.'
  if [[ $plan != *'No packages will be installed, upgraded, or removed.'* &&
    ! $plan =~ (^|$'\n')[0-9]+\ packages\ upgraded,\ [0-9]+\ newly\ installed,\ 0\ to\ remove([,[:space:]]|$) ]]; then
    printf '%s\n' "$plan" >&2
    die 'APT did not produce an installation plan with zero removals.'
  fi
  "${command[@]}" --download-only install "$@"
  "${command[@]}" install "$@"
  for package in "$@"; do
    names+=("${package%%=*}")
  done
  assert_installed "${names[@]}"
}

clean_apt() {
  aptitude clean
  rm -rf /var/lib/apt/lists/*
}

verify_llvm_candidate() {
  local package=$1 policy candidate
  policy=$(apt-cache policy "$package")
  candidate=$(awk '$1 == "Candidate:" { print $2 }' <<<"$policy")
  [[ -n $candidate && $candidate != '(none)' ]] ||
    die "The official LLVM suite $suite has no candidate for $package."
  # APT can merge records from multiple origins that publish the same version.
  # Require every downloadable record of the selected version to be from this suite.
  if ! awk -v version="$candidate" -v repo="$repo" -v suite="$suite/main" -v arch="$arch" '
    $1 == "***" { selected = ($2 == version); next }
    NF == 2 && $2 ~ /^-?[0-9]+$/ { selected = ($1 == version); next }
    selected && $NF == "Packages" {
      if ($2 != repo || $3 != suite || $4 != arch) wrong = 1
      else found = 1
    }
    END { exit !found || wrong }
  ' <<<"$policy"; then
    die "The $package candidate ($candidate) is not exclusive to $repo $suite for $arch."
  fi
  printf '%s\n' "$candidate"
}

register_llvm() {
  local temp key_fingerprints
  temp=$(mktemp -d)
  mkdir -m 0700 "$temp/gnupg"
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    https://apt.llvm.org/llvm-snapshot.gpg.key \
    --output "$temp/llvm.asc"
  key_fingerprints=$(gpg --batch --homedir "$temp/gnupg" --with-colons --show-keys "$temp/llvm.asc" |
    awk -F: '$1 == "pub" { primary = 1 } $1 == "fpr" && primary { print $10; primary = 0 }')
  [[ $key_fingerprints == 6084F3CF814B57C1CF12EFD515CF4D18AF4F7421 ]] ||
    die 'Unexpected signing key fingerprint for apt.llvm.org.'
  install -D -m 0644 "$temp/llvm.asc" /etc/apt/keyrings/llvm.asc
  rm -rf -- "$temp"

  cat >/etc/apt/sources.list.d/llvm.sources <<SOURCES
Types: deb
URIs: $repo/
Suites: $suite
Components: main
Architectures: $arch
Signed-By: /etc/apt/keyrings/llvm.asc
SOURCES

  cat >/etc/apt/preferences.d/llvm.pref <<PREFERENCES
Package: ${llvm_packages[*]}
Pin: origin apt.llvm.org
Pin-Priority: 990
PREFERENCES
}

install_development() {
  local major=$1 codename repo suite arch package candidate installed
  local -a common llvm_packages llvm_candidates=()
  # shellcheck source=/dev/null
  codename=$(. /etc/os-release && printf '%s\n' "$VERSION_CODENAME")
  case $codename in
    noble | resolute) ;;
    *) die "Unsupported Ubuntu codename: $codename" ;;
  esac
  [[ $major =~ ^[1-9][0-9]*$ ]] || die "Invalid LLVM major: $major"
  arch=$(dpkg --print-architecture)
  repo="https://apt.llvm.org/$codename"
  suite="llvm-toolchain-$codename-$major"
  local line
  common=()
  llvm_packages=()
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -z $line || $line == \#* ]] || common+=("$line")
  done </tmp/manifests/common.txt
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -z $line || $line == \#* ]] || llvm_packages+=("${line/@VERSION@/$major}")
  done </tmp/manifests/llvm.txt
  (("${#common[@]}" && "${#llvm_packages[@]}")) || die 'A required package manifest is empty.'

  register_llvm
  refresh_indexes
  for package in "${llvm_packages[@]}"; do
    candidate=$(verify_llvm_candidate "$package") || exit 1
    llvm_candidates+=("$package=$candidate")
  done

  # Deny package-triggered service startup during this layer, including sshd.
  local policy=/usr/sbin/policy-rc.d temporary_policy=0
  if [[ ! -e $policy && ! -L $policy ]]; then
    printf '#!/bin/sh\nexit 101\n' >"$policy"
    chmod 0755 "$policy"
    temporary_policy=1
  fi
  aptitude_install "${common[@]}" "${llvm_candidates[@]}"
  for package in "${llvm_candidates[@]}"; do
    installed=$(dpkg-query -W -f='${Version}' "${package%%=*}")
    [[ $installed == "${package#*=}" ]] || die "Unexpected installed version of ${package%%=*}: $installed"
  done

  # The openssh-server postinst can generate keys even when startup is disabled.
  rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub
  if ((temporary_policy)); then
    rm -- "$policy"
  fi
  rm -rf /tmp/manifests
  clean_apt
}

case ${1:-} in
  bootstrap)
    rm -f /etc/apt/apt.conf.d/docker-clean
    rm -rf /var/lib/apt/lists/*
    apt-get -o APT::Update::Error-Mode=any update
    apt-get -y --no-remove --install-recommends --download-only install aptitude
    apt-get -y --no-remove --install-recommends install aptitude
    assert_installed aptitude
    clean_apt
    ;;
  prerequisites)
    refresh_indexes
    aptitude_install ca-certificates curl gnupg unminimize
    # Only unminimize's status governs this pipeline. yes normally receives SIGPIPE.
    (
      set +o pipefail
      yes | unminimize
    )
    clean_apt
    ;;
  development)
    install_development "${2:?Missing LLVM major}"
    ;;
  *)
    die 'Expected bootstrap, prerequisites, or development.'
    ;;
esac
