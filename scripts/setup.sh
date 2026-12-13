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
  local url=$1 digest=$2 output=$3 release=$4
  curl --disable --fail --show-error --silent --location --proto '=https' --proto-redir '=https' \
    --output "$output" "$url" || die "$release: asset download failed."
  printf '%s  %s\n' "$digest" "$output" | sha256sum --check --status ||
    die "$release: SHA-256 verification failed."
  printf 'setup: %s: SHA-256 %s verified\n' "$release" "$digest" >&2
}

resolve_release_asset() {
  local tool=$1 arch=$2 asset_arch=$3 metadata=$4 repo tag_prefix=v tag name url
  case $tool in
    mise) repo=jdx/mise ;;
    uv) repo=astral-sh/uv tag_prefix='' ;;
    atuin) repo=atuinsh/atuin ;;
    *) die "Unknown release tool: $tool" ;;
  esac

  curl --disable --fail --show-error --silent --location --proto '=https' --proto-redir '=https' \
    --header 'Accept: application/vnd.github+json' --output "$metadata" "https://api.github.com/repos/$repo/releases/latest" ||
    die "$tool ($arch): latest release API request failed."
  tag=$(jq -ers --arg prefix "$tag_prefix" '
    if length == 1 and (.[0] | type == "object") then .[0]
    else error("expected one release object") end
    | if (.tag_name | type == "string" and test("\\A" + $prefix + "[0-9]+\\.[0-9]+\\.[0-9]+\\z"))
         then .tag_name else error("invalid stable release tag") end
  ' "$metadata") || die "$tool ($arch): release JSON or tag validation failed."

  case $tool in
    mise) name=mise-$tag-linux-$asset_arch ;;
    *) name=$tool-$asset_arch.tar.gz ;;
  esac
  url=https://github.com/$repo/releases/download/$tag/$name
  jq -er --arg name "$name" --arg url "$url" --arg tag "$tag" '
    if (.draft == false and .prerelease == false) then .assets
    else error("expected a published stable release with boolean release flags") end
    | if type == "array" and all(.[]; type == "object" and (.name | type == "string"))
      then map(select(.name == $name)) else error("invalid assets array") end
    | if length == 1 then .[0] else error("expected exactly one matching asset") end
    | if .state == "uploaded" and .browser_download_url == $url
        and (.digest | type == "string" and test("\\Asha256:[0-9a-fA-F]{64}\\z"))
      then [$tag, $name, .browser_download_url, (.digest | ltrimstr("sha256:") | ascii_downcase)] | @tsv
      else error("invalid asset state, URL or SHA-256 digest") end
  ' "$metadata" || die "$tool ($arch, $tag): $name failed asset metadata validation."
}

install_release_tool() {
  local tool=$1 arch=$2 asset_arch=$3 temp=$4 release tag name url digest context archive command version
  local -a commands
  release=$(resolve_release_asset "$tool" "$arch" "$asset_arch" "$temp/release.json") ||
    die "$tool ($arch): latest release resolution failed."
  IFS=$'\t' read -r tag name url digest <<<"$release" ||
    die "$tool ($arch): could not read the validated release."
  context="$tool ($arch, $tag), $name"
  printf 'setup: %s: selected\n' "$context" >&2
  archive=$temp/$name
  if [[ $tool == mise ]]; then archive=$temp/mise; fi
  fetch_asset "$url" "$digest" "$archive" "$context" || die "$context: fetch failed."

  case $tool in
    mise) commands=(mise) ;;
    uv)
      tar -xzf "$archive" -C "$temp" --strip-components=1 "uv-$asset_arch/uv" "uv-$asset_arch/uvx" ||
        die "$context: archive extraction failed."
      commands=(uv uvx)
      ;;
    atuin)
      tar -xzf "$archive" -C "$temp" --strip-components=1 "atuin-$asset_arch/atuin" ||
        die "$context: archive extraction failed."
      commands=(atuin)
      ;;
    *) die "Unknown release tool: $tool" ;;
  esac
  for command in "${commands[@]}"; do
    # The standalone mise download has no archive mode bits to preserve.
    [[ -f $temp/$command && ! -L $temp/$command && -s $temp/$command && ($tool == mise || -x $temp/$command) ]] ||
      die "$context: invalid executable $command."
  done
  for command in "${commands[@]}"; do
    install -m 0755 -- "$temp/$command" /usr/local/bin/ || die "$context: $command installation failed."
    version=$("/usr/local/bin/$command" --version) || die "$context: $command version check failed."
    printf 'setup: %s: installed %s\n' "$context" "$version" >&2
  done
}

setup_tools() (
  local arch=$1 temp mise_arch target
  case $arch in
    amd64)
      mise_arch=x64
      target=x86_64-unknown-linux-gnu
      ;;
    arm64)
      mise_arch=arm64
      target=aarch64-unknown-linux-gnu
      ;;
    *) die "Unsupported release asset architecture: $arch" ;;
  esac
  temp=$(mktemp -d) || die "CLI tools ($arch): could not create a temporary directory."
  trap 'rm -rf -- "$temp" || die "Could not remove release temporary files: $temp"' EXIT
  install_release_tool mise "$arch" "$mise_arch" "$temp"
  install_release_tool uv "$arch" "$target" "$temp"
  install_release_tool atuin "$arch" "$target" "$temp"
)

development_home() {
  local username=$1 account name uid gid home owner
  validate_username "$username"
  account=$(getent passwd "$username") || die "Could not look up development account $username."
  IFS=: read -r name _ uid gid _ home _ <<<"$account" || die "Invalid passwd record for $username."
  validate_ids "$uid" "$gid"
  [[ $name == "$username" && $home == "/home/$username" && -d $home && ! -L $home ]] ||
    die "Unexpected passwd home for $username: $home"
  owner=$(stat -c '%u:%g' -- "$home") || die "Could not stat home $home."
  [[ $owner == "$uid:$gid" ]] || die "Unexpected ownership for home $home."
  printf '%s\n' "$home"
}

read_ca_environment() {
  # Read root-installed KEY=value lines as data, without shell evaluation.
  if [[ -e /etc/dockerfiles/custom-ca.env ]]; then
    mapfile -t ca_environment </etc/dockerfiles/custom-ca.env || die 'Cannot read the custom CA settings.'
  fi
}

run_in_development_home() (
  local username=$1 home=$2
  shift 2
  cd -- "$home" || die "Could not enter development home $home."
  local -a ca_environment=()
  read_ca_environment
  runuser -u "$username" -- env -i "HOME=$home" "USER=$username" "LOGNAME=$username" \
    "LANG=$LANG" 'PATH=/usr/local/bin:/usr/bin:/bin' "${ca_environment[@]}" "$@"
)

verify_mise_settings() {
  local username=$1 home=$2 settings
  settings=$(run_in_development_home "$username" "$home" mise settings ls --all --json-extended) ||
    die "mise for $username: could not read settings JSON."
  # mise lists file settings over the effective rows. Require the trusted global
  # source for each policy in the isolated environment.
  jq -es --arg config "$home/.config/mise/config.toml" '
    def check($path; $expected):
      ($path | join(".")) as $key
      | (try getpath($path) catch null) as $entry
      | if ($entry | type) != "object" or $entry.source != $config then
          error($key + " must come from " + $config)
        else
          ($entry.value | if type == "array" then sort else . end) as $actual
          | if $actual == $expected then .
            else error("\($key): expected \($expected | tojson), got \($actual | tojson)") end
        end;
    if length == 1 and (.[0] | type == "object") then .[0]
    else error("expected one settings object") end
    | check(["auto_install"]; false)
    | check(["idiomatic_version_file_enable_tools"]; ["go", "node", "python", "rust"])
    | check(["python", "compile"]; false)
    | check(["python", "github_attestations"]; true)
    | check(["node", "compile"]; false)
    | check(["node", "verify"]; true)
    | check(["node", "gpg_verify"]; true)
    | check(["go", "skip_checksum"]; false)
  ' <<<"$settings" >/dev/null || die "mise for $username: settings JSON or policy validation failed."
  printf 'setup: verified effective mise settings for %s\n' "$username" >&2
}

mise_config_state() {
  local home=$1 config=$1/.config/mise/config.toml resolved owner identity checksum
  [[ -f $config && ! -L $config ]] || die "Expected a regular mise config at $config."
  resolved=$(realpath -e -- "$config") || die "Could not resolve mise config $config."
  [[ $resolved == "$config" ]] || die "Unexpected symlink in mise config path $config."
  owner=$(stat -c '%u:%g' -- "$home") || die "Could not stat home $home."
  identity=$(stat -c '%u:%g %d:%i %a' -- "$config") || die "Could not stat mise config $config."
  [[ ${identity%% *} == "$owner" ]] || die "Unexpected ownership for $config."
  checksum=$(sha256sum -- "$config") || die "Could not checksum mise config $config."
  printf '%s\n' "$identity $checksum"
}

owned_sdk_path() {
  local home=$1 owner=$2 path=$3 resolved owners
  [[ $path == "$home"/* ]] || die "SDK path is outside $home: $path"
  resolved=$(realpath -e -- "$path") || die "Could not resolve SDK path $path."
  [[ $resolved == "$home"/* ]] || die "SDK path resolves outside $home: $path"
  owners=$(stat -c '%u:%g' -- "$path" "$resolved") || die "Could not stat SDK path $path."
  [[ $owners == "$owner"$'\n'"$owner" ]] || die "Unexpected ownership for SDK path $path."
  printf '%s\n' "$resolved"
}

verify_sdk_executable() {
  local username=$1 home=$2 owner=$3 sdk=$4 path=$5 resolved
  resolved=$(owned_sdk_path "$home" "$owner" "$path") || die "Could not verify SDK executable $path."
  [[ $resolved == "$sdk"/* && -f $resolved ]] ||
    die "mise for $username: $path is not a file in SDK $sdk."
  run_in_development_home "$username" "$home" test -x "$path" ||
    die "mise for $username: $path is not executable."
}

verify_rust_toolchain() {
  local username=$1 home=$2 owner=$3 version=$4 rustup=$5 active toolchain host components component command path
  local -a rustup_command=(env MISE_AUTO_INSTALL=false mise exec -- /usr/bin/env RUSTUP_AUTO_INSTALL=0 "$rustup")
  active=$(run_in_development_home "$username" "$home" "${rustup_command[@]}" show active-toolchain) ||
    die "mise for $username: Rustup could not determine the active toolchain."
  read -r toolchain _ <<<"$active" || die "mise for $username: invalid active Rust toolchain."
  [[ $toolchain == "$version"-* ]] ||
    die "mise for $username: expected active Rust $version, got $toolchain."
  host=${toolchain#"$version"-}
  [[ $host =~ ^[a-z0-9_]+(-[a-z0-9_]+)+$ ]] ||
    die "mise for $username: invalid host target in Rust toolchain $toolchain."
  components=$(run_in_development_home "$username" "$home" "${rustup_command[@]}" \
    component list --installed --toolchain "$toolchain") ||
    die "mise for $username: could not list installed components for $toolchain."
  # Rustup can print bare names or append the host triple.
  components=$(awk -v host="$host" '
    { sub("-" host "$", ""); if ($0 == "llvm-tools-preview") $0 = "llvm-tools"; print }
  ' <<<"$components") || die "mise for $username: could not read components for $toolchain."
  for component in rustc cargo rust-std rust-docs rustfmt clippy rust-analyzer rust-src llvm-tools; do
    [[ $'\n'"$components"$'\n' == *$'\n'"$component"$'\n'* ]] ||
      die "mise for $username: $toolchain is missing Rust component $component."
  done
  for command in rustc cargo rustdoc; do
    path=$(run_in_development_home "$username" "$home" env RUSTUP_AUTO_INSTALL=0 "$rustup" \
      which --toolchain "$toolchain" "$command") ||
      die "mise for $username: $toolchain could not locate $command."
    verify_sdk_executable "$username" "$home" "$owner" "$home/.rustup" "$path"
  done
}

verify_mise_sdk_contents() {
  local username=$1 home=$2 owner=$3 tool=$4 version=$5 sdk=$6 command path
  local -a commands
  case $tool in
    python) commands=(python python3 pip) ;;
    rust) commands=(rustc cargo rustup) ;;
    go) commands=(go gofmt) ;;
    node) commands=(node npm npx) ;;
    *) die "Unknown SDK: $tool" ;;
  esac
  for command in "${commands[@]}"; do
    path=$(run_in_development_home "$username" "$home" mise which "$command") ||
      die "mise for $username: $tool@$version could not locate $command."
    verify_sdk_executable "$username" "$home" "$owner" "$sdk" "$path"
    case $command in
      python)
        run_in_development_home "$username" "$home" "$path" -I -B -c '
import pip
import sys
import sysconfig
import venv
from pathlib import Path

header = (Path(sysconfig.get_path("include")) / "Python.h").resolve()
if not header.is_file() or not header.is_relative_to(sys.argv[1]):
    raise SystemExit(f"Missing Python.h in the selected mise SDK: {header}")
' "$sdk" || die "mise for $username: Python $version requires pip, venv and development headers."
        ;;
      rustup) verify_rust_toolchain "$username" "$home" "$owner" "$version" "$path" ;;
    esac
  done
}

verify_mise_go_environment() {
  local username=$1 home=$2 owner=$3 sdk=$4 environment goroot gobin expected_gobin
  environment=$(run_in_development_home "$username" "$home" env MISE_AUTO_INSTALL=false mise exec -- \
    /usr/bin/printenv GOROOT GOBIN GOTOOLCHAIN) ||
    die "mise for $username: could not read GOROOT, GOBIN and GOTOOLCHAIN."
  { IFS= read -r goroot && IFS= read -r gobin; } <<<"$environment" ||
    die "mise for $username: invalid Go SDK paths."
  [[ $environment == "$goroot"$'\n'"$gobin"$'\n'local ]] ||
    die "mise for $username: expected Go SDK paths and GOTOOLCHAIN=local."
  goroot=$(owned_sdk_path "$home" "$owner" "$goroot") || die "mise for $username: invalid GOROOT."
  gobin=$(owned_sdk_path "$home" "$owner" "$gobin") || die "mise for $username: invalid GOBIN."
  # mise also supports older Go installs with the archive's go/ directory intact.
  expected_gobin=$(realpath -e -- "$sdk/bin") || die "mise for $username: missing Go SDK bin directory."
  [[ -d $goroot && ($goroot == "$sdk" || $goroot == "$sdk/go") ]] ||
    die "mise for $username: GOROOT does not select Go SDK $sdk."
  [[ -d $gobin && $gobin == "$expected_gobin" && $gobin == "$sdk"/* ]] ||
    die "mise for $username: GOBIN does not select the bin directory of Go SDK $sdk."
}

verify_mise_runtimes() {
  local username=$1 home=$2 check_contents=${3:-false}
  local installed tool selector record version path resolved owner owners go_sdk
  installed=$(run_in_development_home "$username" "$home" mise ls --installed --current --json) ||
    die "mise for $username: could not list installed SDKs."
  owner=$(stat -c '%u:%g' -- "$home") || die "Could not stat home $home."
  for tool in python rust go node; do
    selector=latest
    if [[ $tool == node ]]; then selector=lts; fi
    record=$(jq -er --arg tool "$tool" --arg selector "$selector" --arg config "$home/.config/mise/config.toml" '
      .[$tool] | if type == "array" and length == 1 then .[0] else error("expected one SDK") end
      | if .active == true and .installed == true and .requested_version == $selector
          and .source.path == $config
          and (.version | type == "string" and test("\\A[0-9]+\\.[0-9]+\\.[0-9]+\\z"))
          and (.install_path | type == "string")
        then [.version, .install_path] | @tsv else error("expected an active stable SDK") end
    ' <<<"$installed") || die "mise for $username: could not verify installed $tool@$selector."
    IFS=$'\t' read -r version path <<<"$record" || die "mise for $username: invalid $tool SDK record."
    resolved=$(owned_sdk_path "$home" "$owner" "$path") ||
      die "mise for $username: invalid installation path for $tool@$version."
    [[ -d $resolved ]] || die "mise for $username: $tool installation is not a directory: $path"
    if [[ $tool == go ]]; then go_sdk=$resolved; fi
    if [[ $check_contents == true ]]; then
      verify_mise_sdk_contents "$username" "$home" "$owner" "$tool" "$version" "$resolved"
    fi
    printf 'setup: mise for %s: installed %s@%s (%s)\n' "$username" "$tool" "$version" "$selector" >&2
  done
  owners=$(stat -c '%u:%g' -- "$home/.cargo" "$home/.rustup") || die "Could not stat Cargo and Rustup homes."
  [[ -d $home/.cargo && -d $home/.rustup && ! -L $home/.cargo && ! -L $home/.rustup &&
    $owners == "$owner"$'\n'"$owner" ]] ||
    die "mise for $username: unexpected native Cargo or Rustup state."
  verify_mise_go_environment "$username" "$home" "$owner" "$go_sdk"
}

setup_runtimes() {
  local username=$1 manifest=$2 home
  home=$(development_home "$username") || die "Could not verify the SDK account $username."
  [[ ! -L $home/.config && ! -e $home/.config/mise && ! -L $home/.config/mise ]] ||
    die "mise for $username: unexpected existing config path."
  run_in_development_home "$username" "$home" install -d -m 0755 "$home/.config/mise" ||
    die "mise for $username: could not create the config directory."
  run_in_development_home "$username" "$home" install -m 0644 -- "$manifest" "$home/.config/mise/config.toml" ||
    die "mise for $username: could not install the SDK manifest."
  verify_mise_settings "$username" "$home"
  run_in_development_home "$username" "$home" mise install >&2 || die "mise for $username: SDK installation failed."
  verify_mise_runtimes "$username" "$home" true

  # Preserve mise's native cache and state. The completed Rustup bootstrap script is transient.
  run_in_development_home "$username" "$home" rm -f -- "$home/.cache/mise/rust/rustup-init" ||
    die "mise for $username: could not remove the completed Rustup bootstrap download."
}

setup_dotfiles() {
  local username=$1 revision=$2 checkout=/opt/dotfiles actual home before after
  local origin=https://github.com/wonmin82/dotfiles.git
  home=$(development_home "$username") || die "Could not verify the dotfiles account $username."
  [[ $revision =~ ^[0-9a-f]{40}$ ]] ||
    die 'Missing or invalid DOTFILES_REVISION. Use scripts/docker-env.sh build.'
  git init -q "$checkout"
  cd -- "$checkout"
  GIT_TERMINAL_PROMPT=0 git fetch --depth=1 "$origin" "$revision"
  git -c advice.detachedHead=false checkout --detach FETCH_HEAD
  actual=$(git rev-parse --verify HEAD)
  [[ $actual == "$revision" ]] || die "Expected dotfiles $revision, received $actual."

  before=$(mise_config_state "$home") || die "Dotfiles $revision: could not check the provisioned mise config."
  local -a ca_environment=()
  read_ca_environment
  local -a environment=(env -i "PATH=$PATH" "LANG=$LANG" "${ca_environment[@]}")
  "${environment[@]}" HOME=/root USER=root LOGNAME=root \
    bash ./install-ubuntu-config.sh --system --force </dev/null
  local -a as_user=(runuser -u "$username" -- "${environment[@]}"
    "HOME=$home" "USER=$username" "LOGNAME=$username" bash)
  "${as_user[@]}" ./install-ubuntu-config.sh --force </dev/null
  "${as_user[@]}" ./install-vim-config.sh --force </dev/null
  "${as_user[@]}" ./install-zsh-config.sh --force </dev/null
  after=$(mise_config_state "$home") || die "Dotfiles $revision: mise config path or ownership changed."
  [[ $before == "$after" ]] || die "Dotfiles $revision: the provisioned mise config was modified or replaced."
  verify_mise_settings "$username" "$home"
  verify_mise_runtimes "$username" "$home"
  printf 'setup: dotfiles %s preserved the mise config and effective policy for %s\n' "$revision" "$username" >&2
}

setup_ssh() {
  local username=$1 uid=$2 gid=$3
  validate_username "$username"
  validate_ids "$uid" "$gid"
  printf '\nAllowUsers %s\n' "$username" >>/etc/ssh/sshd_config
  local -a ca_environment=()
  read_ca_environment
  if ((${#ca_environment[@]})); then
    # Extend the existing directive so its locale and PATH reach every SSH session.
    sed -i "/^SetEnv /s|$| ${ca_environment[*]}|" /etc/ssh/sshd_config
  fi
  sed -i -e "s/@DEV_USER@/$username/" -e "s/@DEV_UID@/$uid/" -e "s/@DEV_GID@/$gid/" \
    /usr/local/sbin/dockerfiles-entrypoint
}

case ${1:-} in
  validate-user) validate_username "${2:-}" ;;
  account) setup_account "${2:?Missing username}" "${3:?Missing UID}" "${4:?Missing GID}" "${5:?Missing LLVM major}" ;;
  tools) setup_tools "${2:?Missing target architecture}" ;;
  runtimes) setup_runtimes "${2:?Missing username}" "${3:?Missing mise manifest}" ;;
  dotfiles) setup_dotfiles "${2:?Missing username}" "${3:-}" ;;
  ssh) setup_ssh "${2:?Missing username}" "${3:?Missing UID}" "${4:?Missing GID}" ;;
  *) die 'Expected validate-user, account, tools, runtimes, dotfiles, or ssh.' ;;
esac
