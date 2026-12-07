#!/usr/bin/env bash
# Runs only in image build layers, after system packages are installed.
set -euo pipefail

die() {
  printf 'setup: %s\n' "$*" >&2
  exit 1
}

setup_account() {
  local uid=$1 gid=$2 major=$3
  local existing_user existing_group users_of_group command target
  local account_regex='^ubuntu:[^:]*:1000:1000:[^:]*:/home/ubuntu:/bin/(ba)?sh$'
  local value
  for value in "$uid" "$gid"; do
    if [[ ! $value =~ ^[1-9][0-9]{0,9}$ ]] || ((value > 4294967294)); then
      die "UID and GID must be nonzero decimal IDs: $value"
    fi
  done
  if getent passwd developer >/dev/null || getent group developer >/dev/null; then
    die 'The developer user or group already exists.'
  fi
  [[ ! -e /home/developer && ! -L /home/developer ]] || die '/home/developer already exists.'

  existing_user=$(getent passwd "$uid") || [[ $? == 2 ]] || die 'UID lookup failed.'
  existing_group=$(getent group "$gid") || [[ $? == 2 ]] || die 'GID lookup failed.'
  if [[ -n $existing_user ]]; then
    [[ $existing_user =~ $account_regex ]] || die "UID $uid belongs to an unexpected account."
    [[ ! -L /home/ubuntu && (! -e /home/ubuntu || -d /home/ubuntu) ]] ||
      die 'The Ubuntu account has an unexpected home directory.'
    if [[ -d /home/ubuntu ]]; then
      [[ $(stat -c '%u:%g' /home/ubuntu) == 1000:1000 ]] ||
        die 'The Ubuntu home directory has unexpected ownership.'
    fi
  fi
  if [[ -n $existing_group ]]; then
    [[ $existing_group == ubuntu:x:1000: ]] || die "GID $gid belongs to an unexpected or shared group."
    users_of_group=$(getent passwd | awk -F: -v gid="$gid" '$4 == gid {print $1}')
    if [[ -n $users_of_group && ($users_of_group != ubuntu || -z $existing_user) ]]; then
      die "GID $gid is in use by a retained account. Select an unused --gid."
    fi
    groupmod --new-name developer ubuntu
  else
    groupadd --gid "$gid" developer
  fi

  if [[ -n $existing_user ]]; then
    usermod --login developer --home /home/developer --move-home --gid developer \
      --groups '' --shell /bin/zsh --password '*' --expiredate '' ubuntu
  else
    useradd --uid "$uid" --gid developer --create-home --home-dir /home/developer \
      --shell /bin/zsh --password '*' developer
  fi
  install -d -o developer -g developer -m 0750 /home/developer
  printf 'developer ALL=(ALL:ALL) NOPASSWD: ALL\n' >/etc/sudoers.d/developer
  chmod 0440 /etc/sudoers.d/developer
  visudo -cf /etc/sudoers
  install -d -o root -g root -m 0755 /etc/ssh/authorized_keys

  locale-gen en_US.UTF-8
  update-locale LANG=en_US.UTF-8
  ln -sfn /usr/share/zoneinfo/Asia/Seoul /etc/localtime
  printf 'Asia/Seoul\n' >/etc/timezone

  for command in clang clang++ clangd clang-format clang-tidy llvm-config llvm-ar llvm-nm \
    llvm-ranlib llvm-objdump llvm-readelf lld ld.lld lldb flang mlir-opt; do
    target=/usr/lib/llvm-$major/bin/$command
    [[ -f $target && -x $target ]] || die "LLVM command target is missing: $target"
    # -T also refuses a conflicting directory or a symlink to one.
    ln -sT -- "$target" "/usr/local/bin/$command"
  done
}

fetch_asset() {
  local url=$1 digest=$2 output=$3
  curl --fail --show-error --silent --location --proto '=https' --proto-redir '=https' \
    --output "$output" "$url"
  printf '%s  %s\n' "$digest" "$output" | sha256sum --check
}

setup_tools() {
  local temp mise_arch target mise_sha uv_sha atuin_sha
  local mise_version=2026.12.5 uv_version=0.13.13 atuin_version=18.26.0
  local releases=https://github.com
  # SHA-256 digests from the official GitHub Release asset metadata for these tags.
  case $1 in
    amd64)
      mise_arch=x64
      target=x86_64-unknown-linux-gnu
      mise_sha=144e9d71401f86e975375a1b466e8ee419f2e0c3f7a5d5d217e436545e1cc624
      uv_sha=f5721ccf97321af0b405ca7d615a830a332848e3dfb293bcd93e95c829ab37a9
      atuin_sha=46c3881c3ed7e1d9e4172c0b291a51a15b8286747550602ad76195d4223a1508
      ;;
    arm64)
      mise_arch=arm64
      target=aarch64-unknown-linux-gnu
      mise_sha=6a229559d0f862ab0d336bea6878fe969b4833c3ee334506fb1c9b20c65365c6
      uv_sha=0fde2c32458c8679c6abfd391a99a3c313527d777859ac2331aa9882bff0aa9e
      atuin_sha=f357ccfa8990c7049f937c9f4fdf0b644720980c25145aeea07354c3102e2461
      ;;
    *) die "Unsupported release asset architecture: $1" ;;
  esac
  temp=$(mktemp -d)

  fetch_asset "$releases/jdx/mise/releases/download/v$mise_version/mise-v$mise_version-linux-$mise_arch" \
    "$mise_sha" "$temp/mise"
  fetch_asset "$releases/astral-sh/uv/releases/download/$uv_version/uv-$target.tar.gz" \
    "$uv_sha" "$temp/uv.tar.gz"
  fetch_asset "$releases/atuinsh/atuin/releases/download/v$atuin_version/atuin-$target.tar.gz" \
    "$atuin_sha" "$temp/atuin.tar.gz"

  tar -xzf "$temp/uv.tar.gz" -C "$temp" --strip-components=1 "uv-$target/uv" "uv-$target/uvx"
  tar -xzf "$temp/atuin.tar.gz" -C "$temp" --strip-components=1 "atuin-$target/atuin"
  install -m 0755 "$temp/mise" "$temp/uv" "$temp/uvx" "$temp/atuin" /usr/local/bin/
  rm -rf -- "$temp"
}

setup_dotfiles() {
  local revision=$1 checkout=/opt/dotfiles actual
  local origin=https://github.com/wonmin82/dotfiles.git
  [[ $revision =~ ^[0-9a-f]{40}$ ]] ||
    die 'Missing or invalid DOTFILES_REVISION. Use scripts/docker-env.sh build.'
  git init -q "$checkout"
  cd -- "$checkout"
  GIT_TERMINAL_PROMPT=0 git fetch --depth=1 "$origin" "$revision"
  git -c advice.detachedHead=false checkout --detach FETCH_HEAD
  actual=$(git rev-parse --verify HEAD)
  [[ $actual == "$revision" ]] || die "Expected dotfiles $revision, received $actual."

  local -a environment=(env -i "PATH=$PATH" "LANG=$LANG")
  "${environment[@]}" HOME=/root USER=root LOGNAME=root \
    bash ./install-ubuntu-config.sh --system --force </dev/null
  local -a as_developer=(runuser -u developer -- "${environment[@]}"
    HOME=/home/developer USER=developer LOGNAME=developer bash)
  "${as_developer[@]}" ./install-ubuntu-config.sh --force </dev/null
  "${as_developer[@]}" ./install-vim-config.sh --force </dev/null
  "${as_developer[@]}" ./install-zsh-config.sh --force </dev/null
}

case ${1:-} in
  account) setup_account "${2:?Missing UID}" "${3:?Missing GID}" "${4:?Missing LLVM major}" ;;
  tools) setup_tools "${2:?Missing target architecture}" ;;
  dotfiles) setup_dotfiles "${2:-}" ;;
  *) die 'Expected account, tools, or dotfiles.' ;;
esac
