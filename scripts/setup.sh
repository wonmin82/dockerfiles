#!/usr/bin/env bash
# Account changes and installation run only in image build layers. The host
# CLI also runs validate-user, so the file must stay parseable by Bash 3.2.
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

# The official mise release key, its keyserver and the signed installer. The
# key is retrieved at build time; only its full primary fingerprint is pinned.
readonly mise_key_fingerprint=24853EC9F655CE80B48E6C3A8B81C9D17413A06D
readonly mise_keyserver=hkps://keys.openpgp.org
readonly mise_installer_url=https://mise.jdx.dev/install.sh.sig
readonly mise_release_url=https://github.com/jdx/mise/releases/download

# Print the mise platform and the Rust host triple for a Debian architecture.
platform_for() {
  case $1 in
    amd64) printf '%s\n' 'linux-x64 x86_64-unknown-linux-gnu' ;;
    arm64) printf '%s\n' 'linux-arm64 aarch64-unknown-linux-gnu' ;;
    *) die "Unsupported architecture: $1" ;;
  esac
}

https_fetch() {
  local url=$1 output=$2 context=$3
  curl --disable --fail --show-error --silent --location --proto '=https' --proto-redir '=https' \
    --output "$output" "$url" || die "$context: download failed: $url"
}

# Read a gpg --with-colons listing that must hold only the primary key $1.
# Print the keys that may sign for it: the primary key when it can sign and
# each signing subkey that is not revoked, expired, disabled or invalid.
gpg_key_signers() {
  awk -F: -v expected="$1" '
    function reject(reason) { print reason; failed = 1; exit 1 }
    $1 == "pub" { keys++; record = "pub"; usable = ($2 !~ /^[deir]$/); signs = ($12 ~ /s/); next }
    $1 == "sub" { record = "sub"; usable = ($2 !~ /^[deir]$/); signs = ($12 ~ /s/); next }
    $1 == "fpr" && record != "" {
      if (record == "pub") {
        primary = $10
        if (!usable) reject("primary key " $10 " is revoked, expired, disabled or invalid")
      }
      if (usable && signs) signers[++count] = $10
      record = ""
    }
    END {
      if (failed) exit 1
      if (keys != 1 || primary != expected) reject("expected only the primary key " expected ", found " keys + 0 " key(s) with primary " primary)
      if (!count) reject("primary key " expected " has no usable signing key")
      for (i = 1; i <= count; i++) print signers[i]
    }
  '
}

# Read gpg --status-file output. Print the signing key of exactly one good and
# valid signature whose primary key is $1, or print the reason and fail.
gpg_status_signer() {
  awk -v expected="$1" '
    function reject(reason) { print reason; failed = 1; exit 1 }
    $1 != "[GNUPG:]" { reject("unexpected GnuPG status output") }
    $2 ~ /^(BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|KEYEXPIRED|KEYREVOKED|SIGEXPIRED|NO_PUBKEY|BADARMOR|NODATA|UNEXPECTED|FAILURE|ERROR|ENC_TO|BEGIN_DECRYPTION|DECRYPTION_FAILED|NO_SECKEY|TRUST_NEVER)$/ {
      reject("GnuPG reported " $2 (NF > 2 ? " " $3 : ""))
    }
    $2 == "NEWSIG" { signatures++ }
    $2 == "PLAINTEXT" { plaintexts++ }
    $2 == "GOODSIG" { good++; key = $3 }
    $2 == "VALIDSIG" { valid++; signer = $3; primary = (NF == 12 ? $12 : "") }
    END {
      if (failed) exit 1
      if (signatures != 1 || good != 1 || valid != 1) reject("expected exactly one good and valid signature")
      if (plaintexts != 1) reject("expected exactly one signed plaintext")
      if (primary != expected) reject("signature primary key " primary " is not " expected)
      if (key != signer && key != substr(signer, length(signer) - 15)) reject("inconsistent signing key " key " for " signer)
      print signer
    }
  '
}

# Print the only SHA-256 that a checksum list gives for file $1.
signed_sha256() {
  awk -v name="$1" '
    NF == 2 && ($2 == name || $2 == "./" name || $2 == "*" name || $2 == "*./" name) { count++; digest = $1 }
    END {
      if (count != 1 || length(digest) != 64 || digest ~ /[^0-9a-f]/) exit 1
      print digest
    }
  '
}

# Authenticate an inline-signed or clearsigned OpenPGP message with the
# isolated keyring. Only the signed content is written to $3.
gpg_verify_message() {
  local gnupghome=$1 message=$2 output=$3 signers=$4 context=$5 status=$2.status result
  local gpg_status=0 parse_status=0
  gpg --homedir "$gnupghome" --batch --no-tty --no-auto-key-retrieve --status-file "$status" \
    --output "$output" --decrypt "$message" >&2 || gpg_status=$?
  result=$(gpg_status_signer "$mise_key_fingerprint" <"$status") || parse_status=$?
  if ((gpg_status != 0 || parse_status != 0)); then
    # GnuPG can write the content of a message whose signature it rejects.
    rm -f -- "$output"
    ((parse_status != 0)) || result='GnuPG failed despite a valid status'
    die "$context: signature verification failed (gpg exit $gpg_status): ${result:-no GnuPG status}"
  fi
  [[ $'\n'$signers$'\n' == *$'\n'"$result"$'\n'* ]] ||
    die "$context: signing key $result is not a usable signing key of $mise_key_fingerprint."
  printf 'setup: %s: good signature by %s (primary key %s)\n' "$context" "$result" "$mise_key_fingerprint" >&2
}

cleanup_bootstrap() {
  local temp=$1 status=0
  if [[ -d $temp/gnupg ]]; then
    gpgconf --homedir "$temp/gnupg" --kill all || status=1
  fi
  rm -rf -- "$temp" || status=1
  ((status == 0)) || die "mise bootstrap: could not remove the temporary files and GnuPG state in $temp."
}

# Install mise to $2 with its official installer after authenticating the
# installer, then check the installed binary against the signed release digest.
bootstrap_mise() (
  local arch=$1 install_path=$2 platform temp gnupghome listing signers line version build
  local expected actual checksum_source context
  platform=$(platform_for "$arch") || exit 1
  platform=${platform%% *}
  context="mise bootstrap ($arch)"
  [[ ! -e $install_path && ! -L $install_path ]] || die "$context: $install_path already exists."
  temp=$(mktemp -d) || die "$context: could not create a temporary directory."
  trap 'cleanup_bootstrap "$temp"' EXIT
  gnupghome=$temp/gnupg
  mkdir -m 0700 -- "$gnupghome" "$temp/tmp" || die "$context: could not create the temporary GnuPG home."

  printf 'setup: %s: retrieving release key %s from %s\n' "$context" "$mise_key_fingerprint" "$mise_keyserver" >&2
  gpg --homedir "$gnupghome" --batch --no-tty --keyserver "$mise_keyserver" \
    --recv-keys "$mise_key_fingerprint" >&2 ||
    die "$context: could not retrieve release key $mise_key_fingerprint from $mise_keyserver."
  listing=$(gpg --homedir "$gnupghome" --batch --no-tty --with-colons --fixed-list-mode \
    --with-subkey-fingerprints --list-keys) || die "$context: could not list the retrieved release key."
  if ! signers=$(gpg_key_signers "$mise_key_fingerprint" <<<"$listing"); then
    die "$context: unexpected release key from $mise_keyserver: $signers"
  fi

  https_fetch "$mise_installer_url" "$temp/install.sh.sig" "$context: signed installer"
  gpg_verify_message "$gnupghome" "$temp/install.sh.sig" "$temp/install.sh" "$signers" "$context: installer"
  # The installer keeps its own release selection, maturation delay, download
  # fallback and archive checksum check. Its temporary files stay in $temp.
  if ! env MISE_INSTALL_PATH="$install_path" MISE_INSTALL_HELP=0 TMPDIR="$temp/tmp" \
    sh "$temp/install.sh" 2>"$temp/installer.log"; then
    cat -- "$temp/installer.log" >&2
    die "$context: the authenticated installer failed."
  fi
  cat -- "$temp/installer.log" >&2 || die "$context: could not read the installer output."

  [[ -f $install_path && ! -L $install_path ]] || die "$context: $install_path is not a regular file."
  line=$(stat -c '%u:%g %a' -- "$install_path") || die "$context: could not stat $install_path."
  [[ $line == '0:0 755' ]] || die "$context: expected root:root mode 755 for $install_path, found $line."
  # The binary must not run before it matches a signed digest. Its release
  # comes from the installer's report and only selects the checksums to fetch.
  version=$(awk '$1 == "mise:" && $2 == "selected" { count++; version = $3 } END { if (count == 1) print version; else exit 1 }' \
    "$temp/installer.log") || die "$context: the installer did not report exactly one selected release."
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$context: the installer selected an invalid release: $version"
  context="mise $version ($arch)"
  if grep -Fq -- "current_version=\"v$version\"" "$temp/install.sh"; then
    checksum_source='checksums embedded in the signed installer'
  else
    checksum_source='SHASUMS256.txt from GitHub Releases, which the installer does not authenticate'
  fi
  printf 'setup: %s: the installer checked the archive with %s\n' "$context" "$checksum_source" >&2

  # Authenticate the release checksums with the same key and compare them
  # with the installed binary, whichever checksum source the installer used.
  https_fetch "$mise_release_url/v$version/SHASUMS256.asc" "$temp/SHASUMS256.asc" "$context: signed release checksums"
  gpg_verify_message "$gnupghome" "$temp/SHASUMS256.asc" "$temp/SHASUMS256.txt" "$signers" "$context: release checksums"
  expected=$(signed_sha256 "mise-v$version-$platform" <"$temp/SHASUMS256.txt") ||
    die "$context: the signed release checksums do not list mise-v$version-$platform exactly once."
  actual=$(sha256sum <"$install_path") || die "$context: could not hash $install_path."
  actual=${actual%% *}
  [[ $actual == "$expected" ]] ||
    die "$context: $install_path has SHA-256 $actual, but the signed release digest is $expected."
  line=$("$install_path" --version) || die "$context: $install_path --version failed."
  read -r actual build _ <<<"$line" || die "$context: empty mise version output."
  [[ $actual == "$version" && $build == "$platform" ]] || die "$context: unexpected mise version output: $line"
  printf 'setup: %s: installed %s with the signed SHA-256 %s\n' "$context" "$install_path" "$expected" >&2
)

setup_tools() {
  local arch=$1 actual executable
  actual=$(dpkg --print-architecture) || die 'mise bootstrap: could not read the image architecture.'
  [[ $actual == "$arch" ]] || die "mise bootstrap: target architecture $arch differs from the image architecture $actual."
  for executable in /usr/bin/mc /usr/bin/perl; do
    [[ -f $executable && -x $executable ]] || die "Expected an executable at $executable."
    if [[ ${executable##*/} == mc ]]; then
      # MC checks TERM before reporting its version.
      TERM=dumb "$executable" --version || die "$executable --version failed."
    else
      "$executable" --version || die "$executable --version failed."
    fi
  done
  bootstrap_mise "$arch" /usr/local/bin/mise
}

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

# Run mise offline and without automatic installation, so a check never
# resolves a moving request again or installs anything.
run_mise_offline() {
  local username=$1 home=$2
  shift 2
  run_in_development_home "$username" "$home" MISE_OFFLINE=1 MISE_AUTO_INSTALL=false mise "$@"
}

verify_mise_settings() {
  local username=$1 home=$2 settings
  # Read the settings without environment overrides, which would replace the
  # config file as the reported source.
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
    | check(["lockfile"]; true)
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

# Print the identity, ownership, mode and content digest of the global mise
# directory, config and lockfile. Reject links, other owners and missing files.
mise_state() {
  local home=$1 directory=$1/.config/mise owner path resolved identity checksum
  owner=$(stat -c '%u:%g' -- "$home") || die "Could not stat home $home."
  for path in "$directory" "$directory/config.toml" "$directory/mise.lock"; do
    if [[ $path == "$directory" ]]; then
      [[ -d $path && ! -L $path ]] || die "Expected a mise config directory at $path."
    else
      [[ -f $path && ! -L $path ]] || die "Expected a regular file at $path."
    fi
    resolved=$(realpath -e -- "$path") || die "Could not resolve $path."
    [[ $resolved == "$path" ]] || die "Unexpected symlink in the mise path $path."
    identity=$(stat -c '%u:%g %d:%i %a' -- "$path") || die "Could not stat $path."
    [[ ${identity%% *} == "$owner" ]] || die "Unexpected ownership for $path."
    checksum=directory
    if [[ -f $path ]]; then
      checksum=$(sha256sum -- "$path") || die "Could not checksum $path."
    fi
    printf '%s %s\n' "$identity" "$checksum"
  done
}

# Check the configured requests, the global lockfile and the installed mise
# records against the image policy. Print one row per installed tool version:
# tool, version, bound requests, role and install path. Artifact verification
# belongs to mise, so the lockfile's artifact records are not checked here.
mise_tool_rows() {
  local documents=$1 installed=$2 home=$3
  jq -nr --argjson documents "$documents" --argjson installed "$installed" \
    --arg config "$home/.config/mise/config.toml" --arg installs "$home/.local/share/mise/installs" '
    def expected: {
      atuin: ["latest"], bat: ["latest"], btop: ["latest"], delta: ["latest"],
      eza: ["latest"], fd: ["latest"], fzf: ["latest"], "github-cli": ["latest"], go: ["latest"],
      lazydocker: ["latest"], node: ["lts"], python: ["latest", "3.14"], rust: ["stable"],
      uv: ["latest"], vivid: ["latest"], zoxide: ["latest"]
    };
    def requests:
      if type == "array" then map(if type == "object" then .version else . end)
      elif type == "object" then [.version]
      else [.] end;
    def fits($request):
      type == "string" and
      if $request == "latest" then test("\\A[0-9]+(\\.[0-9]+)+\\z")
      elif $request == "lts" then test("\\A[0-9]*[02468]\\.[0-9]+\\.[0-9]+\\z")
      elif $request == "stable" then . == "stable"
      elif $request == "3.14" then test("\\A3\\.14\\.[0-9]+\\z")
      else false end;
    def numbers: split(".") | map(tonumber);
    def binds($request): any(.specifiers[]; . == $request);

    ($documents.config.tools // {}) as $tools
    | ($documents.lock.tools // {}) as $locked
    | (expected | keys) as $names
    | if ($tools | keys) != $names then error("configured tools \($tools | keys | join(" ")) differ from \($names | join(" "))")
      elif ($locked | keys) != $names then error("locked tools \($locked | keys | join(" ")) differ from \($names | join(" "))")
      elif ($installed | keys) != $names then error("installed current tools \($installed | keys | join(" ")) differ from \($names | join(" "))")
      elif $tools.rust.profile != "default"
        or (($tools.rust.components // []) | sort) != ["llvm-tools", "rust-analyzer", "rust-src"] then
        error("rust: expected the default profile with rust-analyzer, rust-src and llvm-tools")
      else . end
    | expected | to_entries[]
    | .key as $tool | .value as $requests
    | $locked[$tool] as $entries | $installed[$tool] as $records
    | ($tools[$tool] | requests) as $configured
    | if $configured != $requests then
        error("\($tool): configured requests \($configured | tojson) differ from \($requests | tojson)")
      elif ($entries | type) != "array" or ($entries | length) == 0
        or any($entries[]; (.version | type) != "string" or (.specifiers | type) != "array") then
        error("\($tool): invalid global lockfile entries")
      elif ([$entries[].specifiers[]] | sort) != ($requests | sort) then
        error("\($tool): the lockfile binds \([$entries[].specifiers[]] | join(", ")), expected \($requests | join(", "))")
      elif ($records | type) != "array" or ($records | map(.version) | sort) != ($entries | map(.version) | sort) then
        error("\($tool): installed versions \([$records[]?.version] | join(", ")) differ from locked \($entries | map(.version) | join(", "))")
      elif $tool == "python"
        and ([$entries[] | select(binds("latest")) | .version | numbers][0]
          < [$entries[] | select(binds("3.14")) | .version | numbers][0]) then
        error("python: the latest request selects an older version than the 3.14 request")
      else . end
    | $entries[] | . as $entry
    | [$records[] | select(.version == $entry.version)] as $matches
    | if ($matches | length) != 1 then error("\($tool)@\($entry.version): expected one installed record")
      elif any($entry.specifiers[]; . as $request | $entry.version | fits($request) | not) then
        error("\($tool)@\($entry.version) does not satisfy \($entry.specifiers | join(", "))")
      elif $matches[0].installed != true or $matches[0].active != true then
        error("\($tool)@\($entry.version) is not installed and active")
      elif $matches[0].source.path != $config then
        error("\($tool)@\($entry.version) is not selected by \($config)")
      elif ($entry | binds($matches[0].requested_version) | not) then
        error("\($tool)@\($entry.version) is selected for \($matches[0].requested_version), not \($entry.specifiers | join(", "))")
      elif ($matches[0].install_path | type) != "string"
        or ($matches[0].install_path | startswith($installs + "/") | not)
        or ($matches[0].install_path | test("/\\.\\.?(/|\\z)|//")) then
        error("\($tool)@\($entry.version): unexpected install path \($matches[0].install_path)")
      else
        [$tool, $entry.version, ($entry.specifiers | join(",")),
          (if ($entry | binds($requests[0])) then "default" else "secondary" end),
          $matches[0].install_path] | @tsv
      end
  '
}

# Print the resolved path of a user-owned path that stays inside $home.
resolve_user_path() {
  local home=$1 owner=$2 path=$3 resolved owners
  [[ $path == "$home"/* ]] || die "Path is outside $home: $path"
  resolved=$(realpath -e -- "$path") || die "Could not resolve $path."
  [[ $resolved == "$home"/* ]] || die "Path resolves outside $home: $path"
  owners=$(stat -c '%u:%g' -- "$path" "$resolved") || die "Could not stat $path."
  [[ $owners == "$owner"$'\n'"$owner" ]] || die "Unexpected ownership for $path."
  printf '%s\n' "$resolved"
}

# Print the resolved directory of a mise installation. Only the Rust entry may
# be a link, and only to the user's Cargo bin directory, where Rustup keeps
# its proxies.
verify_install_root() {
  local home=$1 owner=$2 tool=$3 path=$4 expected=$4 resolved
  [[ $path == "$home/.local/share/mise/installs/"* ]] || die "$tool: installation is outside the mise data directory: $path"
  if [[ $tool == rust ]]; then
    expected=$home/.cargo/bin
    [[ -L $path ]] || die "rust: expected $path to link to $expected."
  else
    [[ -d $path && ! -L $path ]] || die "$tool: installation is not a directory: $path"
  fi
  resolved=$(resolve_user_path "$home" "$owner" "$path") || exit 1
  [[ $resolved == "$expected" && -d $resolved ]] || die "$tool: $path resolves to $resolved instead of $expected."
  printf '%s\n' "$resolved"
}

# Print the resolved path of a user-owned executable file inside $4.
verify_user_executable() {
  local username=$1 home=$2 owner=$3 root=$4 path=$5 resolved
  resolved=$(resolve_user_path "$home" "$owner" "$path") || exit 1
  [[ $resolved == "$root"/* && -f $resolved ]] || die "$path resolves outside $root or to a non-file: $resolved"
  run_in_development_home "$username" "$home" test -x "$path" || die "$path is not executable for $username."
  printf '%s\n' "$resolved"
}

# eza prints its release version on the second line of a fixed banner.
# For other tools, check the first line and ignore terminal colors, a leading
# v and build metadata, as in btop's "1.4.8+commit".
version_output_names() {
  awk -v expected="$1" -v tool="${2-}" '
    tool == "eza" {
      if (NR == 1) header = ($0 == "eza - A modern, maintained replacement for ls")
      if (NR == 2) found = ($0 == "v" expected " [+git]" || $0 == "v" expected " [-git]")
      if (NR == 3) footer = ($0 == "https://github.com/eza-community/eza")
      next
    }
    NR == 1 {
      gsub(sprintf("%c", 27) "\\[[0-9;]*m", "")
      for (i = 1; i <= NF; i++) {
        token = $i
        sub(/^v/, "", token)
        sub(/\+.*/, "", token)
        if (token == expected) found = 1
      }
    }
    END {
      if (tool == "eza") exit !(NR == 3 && header && found && footer)
      exit !found
    }
  '
}

# Convert the global config and lockfile to JSON with the system Python.
readonly toml_documents_json='
import json
import sys
import tomllib

documents = {}
for name, path in zip(("config", "lock"), sys.argv[1:]):
    with open(path, "rb") as file:
        documents[name] = tomllib.load(file)
json.dump(documents, sys.stdout)
'

readonly python_sdk_check='
import pip
import sys
import sysconfig
import venv
from pathlib import Path

root = Path(sys.argv[1])
version = "%d.%d.%d" % sys.version_info[:3]
if version != sys.argv[2]:
    raise SystemExit(f"Expected Python {sys.argv[2]}, found {version}")
for name in ("executable", "prefix", "base_prefix"):
    path = Path(getattr(sys, name)).resolve()
    if not path.is_relative_to(root):
        raise SystemExit(f"sys.{name} is outside the selected mise SDK: {path}")
header = (Path(sysconfig.get_path("include")) / "Python.h").resolve()
if not header.is_file() or not header.is_relative_to(root):
    raise SystemExit(f"Missing Python.h in the selected mise SDK: {header}")
'

verify_rust_toolchain() {
  local username=$1 home=$2 owner=$3 rust_host=$4 rustup=$5 context=$6
  local toolchain=stable-$4 root=$2/.rustup/toolchains/stable-$4 active components component command path version
  active=$(run_in_development_home "$username" "$home" MISE_OFFLINE=1 MISE_AUTO_INSTALL=false RUSTUP_AUTO_INSTALL=0 \
    mise exec -- "$rustup" show active-toolchain) || die "$context: Rustup could not determine the active toolchain."
  read -r active _ <<<"$active" || die "$context: empty active Rust toolchain."
  [[ $active == "$toolchain" ]] || die "$context: expected the active Rust toolchain $toolchain, got $active."
  [[ -d $root && ! -L $root && $(realpath -e -- "$root") == "$root" && $(stat -c '%u:%g' -- "$root") == "$owner" ]] ||
    die "$context: unexpected Rust toolchain directory $root."
  components=$(run_in_development_home "$username" "$home" RUSTUP_AUTO_INSTALL=0 "$rustup" \
    component list --installed --toolchain "$toolchain") ||
    die "$context: could not list installed components for $toolchain."
  # Rustup can print bare names or append the host triple.
  components=$(awk -v host="$rust_host" '
    { sub("-" host "$", ""); if ($0 == "llvm-tools-preview") $0 = "llvm-tools"; print }
  ' <<<"$components") || die "$context: could not read components for $toolchain."
  for component in rustc cargo rust-std rust-docs rustfmt clippy rust-analyzer rust-src llvm-tools; do
    [[ $'\n'"$components"$'\n' == *$'\n'"$component"$'\n'* ]] ||
      die "$context: $toolchain is missing Rust component $component."
  done
  for command in rustc cargo rustdoc; do
    path=$(run_in_development_home "$username" "$home" RUSTUP_AUTO_INSTALL=0 "$rustup" \
      which --toolchain "$toolchain" "$command") || die "$context: $toolchain could not locate $command."
    path=$(verify_user_executable "$username" "$home" "$owner" "$root" "$path") ||
      die "$context: $command is not a user-owned executable in $root."
    if [[ $command == rustc ]]; then
      version=$(run_in_development_home "$username" "$home" "$path" --version) || die "$context: rustc --version failed."
      read -r _ version _ <<<"$version" || die "$context: empty rustc version output."
      [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$context: unexpected rustc version $version."
    fi
  done
  printf 'setup: %s: %s provides rustc %s with the required components\n' "$context" "$toolchain" "$version" >&2
}

verify_mise_go_environment() {
  local username=$1 home=$2 owner=$3 sdk=$4 context=$5 environment goroot gobin expected_gobin
  environment=$(run_mise_offline "$username" "$home" exec -- /usr/bin/printenv GOROOT GOBIN GOTOOLCHAIN) ||
    die "$context: could not read GOROOT, GOBIN and GOTOOLCHAIN."
  { IFS= read -r goroot && IFS= read -r gobin; } <<<"$environment" || die "$context: invalid Go SDK paths."
  [[ $environment == "$goroot"$'\n'"$gobin"$'\n'local ]] ||
    die "$context: expected Go SDK paths and GOTOOLCHAIN=local."
  goroot=$(resolve_user_path "$home" "$owner" "$goroot") || die "$context: invalid GOROOT."
  gobin=$(resolve_user_path "$home" "$owner" "$gobin") || die "$context: invalid GOBIN."
  # mise also supports older Go installs with the archive's go/ directory intact.
  expected_gobin=$(realpath -e -- "$sdk/bin") || die "$context: missing Go SDK bin directory."
  [[ -d $goroot && ($goroot == "$sdk" || $goroot == "$sdk/go") ]] ||
    die "$context: GOROOT does not select Go SDK $sdk."
  [[ -d $gobin && $gobin == "$expected_gobin" && $gobin == "$sdk"/* ]] ||
    die "$context: GOBIN does not select the bin directory of Go SDK $sdk."
}

# Verify one installed tool version from a mise_tool_rows row: its directory,
# executables, default selection, version and essential contents.
verify_tool_installation() {
  local username=$1 home=$2 owner=$3 rust_host=$4 tool version requests role path
  local context root command executable resolved selected output preview listing first=''
  local -a commands
  IFS=$'\t' read -r tool version requests role path <<<"$5" || die "mise for $username: invalid tool row."
  context="mise for $username: $tool@$version"
  root=$(verify_install_root "$home" "$owner" "$tool" "$path") || die "$context: unsafe installation path."
  case $tool in
    github-cli) commands=(gh) ;;
    python) commands=(python python3 pip) ;;
    rust) commands=(rustc cargo rustup) ;;
    go) commands=(go gofmt) ;;
    node) commands=(node npm npx) ;;
    uv) commands=(uv uvx) ;;
    *) commands=("$tool") ;;
  esac
  for command in "${commands[@]}"; do
    # Look up the installed version explicitly, then check that the default
    # lookup, which mise exec also uses, selects the same file.
    executable=$(run_mise_offline "$username" "$home" which "$command" --tool "$tool@$version") ||
      die "$context: mise cannot locate $command."
    resolved=$(verify_user_executable "$username" "$home" "$owner" "$root" "$executable") ||
      die "$context: $command is not a user-owned executable in $root."
    if [[ $role == default ]]; then
      selected=$(run_mise_offline "$username" "$home" which "$command") ||
        die "$context: mise cannot locate the default $command."
      selected=$(realpath -e -- "$selected") || die "$context: cannot resolve the default $command."
      [[ $selected == "$resolved" ]] || die "$context: the default $command is $selected, not $resolved."
    fi
    if [[ -z $first ]]; then first=$executable; fi
  done

  case $tool in
    python)
      run_in_development_home "$username" "$home" "$first" -I -B -c "$python_sdk_check" "$root" "$version" ||
        die "$context: Python requires pip, venv, development headers and an SDK-local prefix."
      if [[ $role == default ]]; then
        run_mise_offline "$username" "$home" exec -- python -I -B -c "$python_sdk_check" "$root" "$version" ||
          die "$context: mise exec does not run this Python as the default."
      fi
      ;;
    rust)
      [[ -d $home/.cargo && -d $home/.rustup && ! -L $home/.cargo && ! -L $home/.rustup &&
        $(stat -c '%u:%g' -- "$home/.cargo" "$home/.rustup") == "$owner"$'\n'"$owner" ]] ||
        die "$context: unexpected native Cargo or Rustup state."
      executable=$(run_mise_offline "$username" "$home" which rustup --tool "$tool@$version") ||
        die "$context: mise cannot locate rustup."
      verify_rust_toolchain "$username" "$home" "$owner" "$rust_host" "$executable" "$context"
      ;;
    go)
      output=$(run_mise_offline "$username" "$home" exec -- go version) || die "$context: go version failed."
      [[ " $output " == *" go$version "* ]] || die "$context: go version reported '$output'."
      verify_mise_go_environment "$username" "$home" "$owner" "$root" "$context"
      ;;
    node)
      output=$(run_in_development_home "$username" "$home" "$first" --version) || die "$context: node --version failed."
      [[ $output == "v$version" ]] || die "$context: node --version reported '$output'."
      ;;
    *)
      for command in "${commands[@]}"; do
        output=$(run_mise_offline "$username" "$home" exec -- "$command" --version) ||
          die "$context: mise exec -- $command --version failed."
        if ! version_output_names "$version" "$tool" <<<"$output"; then
          if [[ $tool == eza ]]; then
            # Show the release banner and quote control characters in one log line.
            preview=$(LC_ALL=C awk '
              NR <= 3 { print substr($0, 1, 160) (length($0) > 160 ? "..." : "") }
              NR == 4 { print "[more lines omitted]"; exit }
            ' <<<"$output")
            printf -v preview '%q' "$preview"
            die "$context: $command --version reported an unexpected banner (expected v$version on line 2): $preview"
          fi
          die "$context: $command --version reported '${output%%$'\n'*}'."
        fi
      done
      case $tool in
        bat)
          for listing in --list-languages --list-themes; do
            output=$(run_mise_offline "$username" "$home" exec -- bat "$listing") ||
              die "$context: bat $listing failed."
            [[ -n $output ]] || die "$context: bat $listing found no embedded assets."
          done
          ;;
        btop)
          [[ -n $(find "$root" -type f -name '*.theme' -print -quit) ]] ||
            die "$context: the distributed btop themes are missing from $root."
          ;;
      esac
      ;;
  esac
  printf 'setup: %s: verified %s request %s at %s\n' "$context" "$role" "$requests" "$root" >&2
}

# Verify the global config, lockfile, SDKs and CLI tools as installed. The
# checks use the recorded resolution and must leave the config and lockfile
# unchanged.
verify_mise_tools() {
  local username=$1 home=$2 arch platform rust_host owner before after documents installed output row
  local -a rows
  arch=$(dpkg --print-architecture) || die "mise for $username: could not read the image architecture."
  platform=$(platform_for "$arch") || exit 1
  read -r platform rust_host <<<"$platform"
  owner=$(stat -c '%u:%g' -- "$home") || die "Could not stat home $home."
  before=$(mise_state "$home") || die "mise for $username: unsafe global config or lockfile."
  documents=$(run_in_development_home "$username" "$home" /usr/bin/python3 -I -c "$toml_documents_json" \
    "$home/.config/mise/config.toml" "$home/.config/mise/mise.lock") ||
    die "mise for $username: could not read the global config and lockfile."
  installed=$(run_mise_offline "$username" "$home" ls --installed --current --json) ||
    die "mise for $username: could not list installed tools."
  output=$(mise_tool_rows "$documents" "$installed" "$home") ||
    die "mise for $username: the tool or lockfile check failed."
  mapfile -t rows <<<"$output"
  for row in "${rows[@]}"; do
    verify_tool_installation "$username" "$home" "$owner" "$rust_host" "$row"
  done
  after=$(mise_state "$home") || die "mise for $username: unsafe global config or lockfile after verification."
  [[ $after == "$before" ]] || die "mise for $username: verification changed the global config or lockfile."
  printf 'setup: mise for %s: verified %d tool installations for %s\n' "$username" "${#rows[@]}" "$platform" >&2
}

setup_runtimes() {
  local username=$1 manifest=$2 home arch platform
  home=$(development_home "$username") || die "Could not verify the mise account $username."
  arch=$(dpkg --print-architecture) || die "mise for $username: could not read the image architecture."
  platform=$(platform_for "$arch") || exit 1
  platform=${platform%% *}
  [[ ! -L $home/.config && ! -e $home/.config/mise && ! -L $home/.config/mise ]] ||
    die "mise for $username: unexpected existing config path."
  run_in_development_home "$username" "$home" install -d -m 0755 "$home/.config/mise" ||
    die "mise for $username: could not create the config directory."
  run_in_development_home "$username" "$home" install -m 0644 -- "$manifest" "$home/.config/mise/config.toml" ||
    die "mise for $username: could not install the tool manifest."
  verify_mise_settings "$username" "$home"
  # Resolve each request once for this platform, then install the locked
  # versions. mise verifies the artifacts natively, and any lock or install
  # failure, including a verification failure, stops the build.
  run_in_development_home "$username" "$home" mise lock --global --platform "$platform" >&2 ||
    die "mise for $username: could not resolve and lock the tools for $platform."
  run_in_development_home "$username" "$home" mise install >&2 || die "mise for $username: tool installation failed."
  verify_mise_tools "$username" "$home"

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

  before=$(mise_state "$home") || die "Dotfiles $revision: could not check the provisioned mise config and lockfile."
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
  after=$(mise_state "$home") || die "Dotfiles $revision: the mise config or lockfile path or ownership changed."
  [[ $before == "$after" ]] || die "Dotfiles $revision: the provisioned mise config or lockfile was modified or replaced."
  verify_mise_settings "$username" "$home"
  verify_mise_tools "$username" "$home"
  printf 'setup: dotfiles %s preserved the mise config, lockfile and tool selection for %s\n' "$revision" "$username" >&2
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

main() {
  case ${1:-} in
    validate-user) validate_username "${2:-}" ;;
    account) setup_account "${2:?Missing username}" "${3:?Missing UID}" "${4:?Missing GID}" "${5:?Missing LLVM major}" ;;
    tools) setup_tools "${2:?Missing target architecture}" ;;
    runtimes) setup_runtimes "${2:?Missing username}" "${3:?Missing mise manifest}" ;;
    dotfiles) setup_dotfiles "${2:?Missing username}" "${3:-}" ;;
    ssh) setup_ssh "${2:?Missing username}" "${3:?Missing UID}" "${4:?Missing GID}" ;;
    *) die 'Expected validate-user, account, tools, runtimes, dotfiles, or ssh.' ;;
  esac
}

# The offline fixture tests source this file for its functions.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
