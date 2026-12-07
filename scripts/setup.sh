#!/usr/bin/env bash
# Account changes and installation run only in image build layers.
set -euo pipefail

die() {
  printf 'setup: %s\n' "$*" >&2
  exit 1
}

validate_username() {
  local LC_ALL=C
  [[ $1 =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] ||
    die 'Username must match ^[a-z_][a-z0-9_-]{0,31}$.'
  case $1 in
    root | daemon | bin | sys | sync | games | man | lp | mail | news | uucp | proxy | www-data | backup | list | irc | nobody) ;;
    _apt | _sshd | sshd | systemd-network | systemd-timesync | messagebus | syslog | uuidd) ;;
    adm | tty | disk | kmem | dialout | cdrom | floppy | tape | sudo | audio | dip | operator | src | shadow | utmp | video | sasl | plugdev | staff | users | nogroup) ;;
    *) return 0 ;;
  esac
  die "Username '$1' is reserved for an Ubuntu system account or group."
}

validate_ids() {
  local value
  for value in "$@"; do
    if [[ ! $value =~ ^[1-9][0-9]{0,9}$ ]] || ((value > 4294967294)); then
      die "UID and GID must be nonzero decimal IDs: $value"
    fi
  done
}

setup_account() {
  local username=$1 uid=$2 gid=$3 major=$4 home sudoers_file
  local named_user named_group existing_user existing_group users_of_group command target
  local account_regex='^ubuntu:[^:]*:1000:1000:[^:]*:/home/ubuntu:/bin/(ba)?sh$'
  validate_username "$username"
  validate_ids "$uid" "$gid"
  home=/home/$username
  sudoers_file=/etc/sudoers.d/$username
  [[ ! -e $sudoers_file && ! -L $sudoers_file ]] || die "Sudoers file $sudoers_file already exists."

  named_user=$(getent passwd "$username") || [[ $? == 2 ]] || die 'User name lookup failed.'
  named_group=$(getent group "$username") || [[ $? == 2 ]] || die 'Group name lookup failed.'
  existing_user=$(getent passwd "$uid") || [[ $? == 2 ]] || die 'UID lookup failed.'
  existing_group=$(getent group "$gid") || [[ $? == 2 ]] || die 'GID lookup failed.'
  if [[ -n $named_user && ($username != ubuntu || $named_user != "$existing_user") ]]; then
    die "User '$username' already exists and cannot be reused for UID $uid."
  fi
  if [[ -n $named_group && ($username != ubuntu || $named_group != "$existing_group") ]]; then
    die "Group '$username' already exists and cannot be reused for GID $gid."
  fi

  if [[ -n $existing_user ]]; then
    [[ $existing_user =~ $account_regex ]] || die "UID $uid belongs to an unexpected account."
    [[ $(getent group ubuntu) == ubuntu:x:1000: ]] ||
      die 'The Ubuntu account has an unexpected primary group.'
    [[ ! -L /home/ubuntu && (! -e /home/ubuntu || -d /home/ubuntu) ]] ||
      die 'The Ubuntu account has an unexpected home directory.'
    if [[ -d /home/ubuntu ]]; then
      [[ $(stat -c '%u:%g' /home/ubuntu) == 1000:1000 ]] ||
        die 'The Ubuntu home directory has unexpected ownership.'
    fi
  fi
  if [[ $username != ubuntu || -z $existing_user ]]; then
    [[ ! -e $home && ! -L $home ]] || die "Home directory $home already exists."
  fi

  if [[ -n $existing_group ]]; then
    [[ $existing_group == ubuntu:x:1000: ]] || die "GID $gid belongs to an unexpected or shared group."
    users_of_group=$(getent passwd | awk -F: -v gid="$gid" '$4 == gid {print $1}')
    if [[ -n $users_of_group && ($users_of_group != ubuntu || -z $existing_user) ]]; then
      die "GID $gid is in use by a retained account. Select an unused --gid."
    fi
    if [[ $username != ubuntu ]]; then groupmod --new-name "$username" ubuntu; fi
  else
    groupadd --gid "$gid" "$username"
  fi

  if [[ -n $existing_user ]]; then
    local -a update=(usermod --gid "$username" --groups '' --shell /bin/zsh --password '*' --expiredate '')
    if [[ $username != ubuntu ]]; then update+=(--login "$username" --home "$home" --move-home); fi
    "${update[@]}" ubuntu
  else
    useradd --uid "$uid" --gid "$username" --create-home --home-dir "$home" \
      --shell /bin/zsh --password '*' "$username"
  fi
  install -d -o "$username" -g "$username" -m 0750 "$home"
  printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$username" >"$sudoers_file"
  chmod 0440 "$sudoers_file"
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
  local username=$1 revision=$2 checkout=/opt/dotfiles actual
  local origin=https://github.com/wonmin82/dotfiles.git
  validate_username "$username"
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
  local -a as_user=(runuser -u "$username" -- "${environment[@]}"
    "HOME=/home/$username" "USER=$username" "LOGNAME=$username" bash)
  "${as_user[@]}" ./install-ubuntu-config.sh --force </dev/null
  "${as_user[@]}" ./install-vim-config.sh --force </dev/null
  "${as_user[@]}" ./install-zsh-config.sh --force </dev/null
}

setup_ssh() {
  local username=$1 uid=$2 gid=$3
  validate_username "$username"
  validate_ids "$uid" "$gid"
  printf '\nAllowUsers %s\n' "$username" >>/etc/ssh/sshd_config
  sed -i -e "s/@DEV_USER@/$username/" -e "s/@DEV_UID@/$uid/" -e "s/@DEV_GID@/$gid/" \
    /usr/local/sbin/dockerfiles-entrypoint
}

case ${1:-} in
  validate-user) validate_username "${2:-}" ;;
  account) setup_account "${2:?Missing username}" "${3:?Missing UID}" "${4:?Missing GID}" "${5:?Missing LLVM major}" ;;
  tools) setup_tools "${2:?Missing target architecture}" ;;
  dotfiles) setup_dotfiles "${2:?Missing username}" "${3:-}" ;;
  ssh) setup_ssh "${2:?Missing username}" "${3:?Missing UID}" "${4:?Missing GID}" ;;
  *) die 'Expected validate-user, account, tools, dotfiles, or ssh.' ;;
esac
