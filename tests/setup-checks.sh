#!/usr/bin/env bash
# Offline fixture tests for the mise bootstrap and tool checks in setup.sh.
# Network, installer, GnuPG, Docker and mise commands are replaced by shell
# functions that return fixtures. Temporary files stay in a private directory.
set -euo pipefail
export LC_ALL=C

cd -- "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=scripts/setup.sh
source scripts/setup.sh

scratch=$(mktemp -d "${TMPDIR:-/tmp}/dockerfiles-setup-checks.XXXXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
# The path checks compare resolved paths, so use the physical location.
scratch=$(cd -- "$scratch" && pwd -P)
passed=0
failed=0
case_status=0

run_case() {
  set +e
  (
    set -e
    "$@"
  ) >"$scratch/stdout" 2>"$scratch/stderr" </dev/null
  case_status=$?
  set -e
}

report() {
  local result=$1 name=$2 detail=${3-}
  if [[ $result == ok ]]; then
    passed=$((passed + 1))
    printf 'ok - %s\n' "$name"
  else
    failed=$((failed + 1))
    printf 'not ok - %s: %s\n' "$name" "$detail"
    sed 's/^/    | /' "$scratch/stdout" "$scratch/stderr"
  fi
}

expect_pass() {
  local name=$1
  shift
  run_case "$@"
  if ((case_status == 0)); then report ok "$name"; else report fail "$name" "exited with $case_status"; fi
}

# expect_fail NAME PATTERN COMMAND...: the command must fail and print PATTERN.
expect_fail() {
  local name=$1 pattern=$2
  shift 2
  run_case "$@"
  if ((case_status == 0)); then
    report fail "$name" 'succeeded unexpectedly'
  elif ! grep -Eq -- "$pattern" "$scratch/stdout" "$scratch/stderr"; then
    report fail "$name" "missing /$pattern/"
  else
    report ok "$name"
  fi
}

# expect_reject NAME COMMAND...: the command must fail; it need not print anything.
expect_reject() {
  local name=$1
  shift
  run_case "$@"
  if ((case_status != 0)); then report ok "$name"; else report fail "$name" 'succeeded unexpectedly'; fi
}

expect_output() {
  local name=$1 pattern=$2
  if grep -Eq -- "$pattern" "$scratch/stdout"; then report ok "$name"; else report fail "$name" "missing /$pattern/"; fi
}

# expect_stderr NAME TEXT: the last case printed TEXT to standard error.
expect_stderr() {
  local name=$1 text=$2
  if grep -Fq -- "$text" "$scratch/stderr"; then report ok "$name"; else report fail "$name" "missing '$text'"; fi
}

readonly fingerprint=$mise_key_fingerprint
readonly other_fingerprint=0123456789ABCDEF0123456789ABCDEF01234567
readonly subkey_fingerprint=1111111111111111111111111111111111111111

#
# GnuPG status and key listings captured from GnuPG 2.4 for the real installer
# and release checksums, with variants for each rejected case.
#
status_good='[GNUPG:] PLAINTEXT 62 1797422771 install.sh
[GNUPG:] PLAINTEXT_LENGTH 18627
[GNUPG:] NEWSIG
[GNUPG:] KEY_CONSIDERED 24853EC9F655CE80B48E6C3A8B81C9D17413A06D 0
[GNUPG:] SIG_ID Z6WdWGLP0hB8WfEkACPh73WGOPA 2026-12-16 1797422771
[GNUPG:] GOODSIG 8B81C9D17413A06D mise releases <release@mise.jdx.dev>
[GNUPG:] VALIDSIG 24853EC9F655CE80B48E6C3A8B81C9D17413A06D 2026-12-16 1797422771 0 4 0 1 10 00 24853EC9F655CE80B48E6C3A8B81C9D17413A06D
[GNUPG:] TRUST_UNDEFINED 0 pgp'
status_bad='[GNUPG:] PLAINTEXT 74 0
[GNUPG:] NEWSIG
[GNUPG:] KEY_CONSIDERED 24853EC9F655CE80B48E6C3A8B81C9D17413A06D 0
[GNUPG:] BADSIG 8B81C9D17413A06D mise releases <release@mise.jdx.dev>
[GNUPG:] FAILURE gpg-exit 33554433'
status_no_key='[GNUPG:] PLAINTEXT 74 0
[GNUPG:] NEWSIG
[GNUPG:] ERRSIG 8B81C9D17413A06D 1 10 01 1797333509 9 24853EC9F655CE80B48E6C3A8B81C9D17413A06D
[GNUPG:] NO_PUBKEY 8B81C9D17413A06D
[GNUPG:] FAILURE gpg-exit 33554433'
status_expired=${status_good/GOODSIG/EXPKEYSIG}
status_revoked=${status_good/GOODSIG/REVKEYSIG}
status_other_signer=${status_good//24853EC9F655CE80B48E6C3A8B81C9D17413A06D/$other_fingerprint}
status_other_signer=${status_other_signer/8B81C9D17413A06D/89ABCDEF01234567}
status_two_signatures=$status_good$'\n'${status_good#*$'\n'*$'\n'}
status_subkey=${status_good/GOODSIG 8B81C9D17413A06D/GOODSIG 1111111111111111}
status_subkey=${status_subkey/VALIDSIG 24853EC9F655CE80B48E6C3A8B81C9D17413A06D/VALIDSIG $subkey_fingerprint}
status_no_plaintext=$(grep -v PLAINTEXT <<<"$status_good")
status_garbage=$status_good$'\nunexpected text'

listing_good='tru::1:1797490844:0:3:1:5
pub:-:4096:1:8B81C9D17413A06D:1704211734:1830442114::-:::scESC::::::23:1797490844:1 https\x3a//keys.openpgp.org\x3a443:
fpr:::::::::24853EC9F655CE80B48E6C3A8B81C9D17413A06D:
uid:-::::1704211734::74F67AE907295168DC0F9BACFCCD2EB68285B051::mise releases <release@mise.jdx.dev>:::::::::1797490844:1:
sub:-:4096:1:261143C501F46C5B:1704211734:1830442114:::::e::::::23:
fpr:::::::::58BBFC6002B54E1829C284F5261143C501F46C5B:'
listing_other=${listing_good//24853EC9F655CE80B48E6C3A8B81C9D17413A06D/$other_fingerprint}
listing_two_keys=$listing_good$'\n'$listing_other
listing_revoked=${listing_good/pub:-:/pub:r:}
listing_signing_subkey=$listing_good$'\nsub:-:4096:1:1111111111111111:1704211734:1830442114:::::s::::::23:\nfpr:::::::::'$subkey_fingerprint:
listing_revoked_subkey=$listing_good$'\nsub:r:4096:1:1111111111111111:1704211734:1830442114:::::s::::::23:\nfpr:::::::::'$subkey_fingerprint:

status_case() { gpg_status_signer "$fingerprint" <<<"$1"; }
listing_case() { gpg_key_signers "$fingerprint" <<<"$1"; }

printf '# GnuPG status and release key checks\n'
expect_pass 'accept the captured installer signature' status_case "$status_good"
expect_output 'report the primary signing key' "^$fingerprint\$"
expect_fail 'reject a bad signature' 'BADSIG' status_case "$status_bad"
expect_fail 'reject a signature by a missing key' 'ERRSIG' status_case "$status_no_key"
expect_fail 'reject a signature by an expired key' 'EXPKEYSIG' status_case "$status_expired"
expect_fail 'reject a signature by a revoked key' 'REVKEYSIG' status_case "$status_revoked"
expect_fail 'reject an untrusted signer' "is not $fingerprint" status_case "$status_other_signer"
expect_fail 'reject two signatures' 'exactly one good' status_case "$status_two_signatures"
expect_fail 'reject a message without signed content' 'signed plaintext' status_case "$status_no_plaintext"
expect_fail 'reject unexpected status output' 'unexpected GnuPG status' status_case "$status_garbage"
expect_pass 'accept a signing subkey bound to the primary key' status_case "$status_subkey"
expect_output 'report the signing subkey' "^$subkey_fingerprint\$"
expect_pass 'accept the captured release key listing' listing_case "$listing_good"
if [[ $(cat "$scratch/stdout") == "$fingerprint" ]]; then
  report ok 'exclude the encryption subkey'
else
  report fail 'exclude the encryption subkey' 'unexpected signing keys'
fi
expect_fail 'reject a fingerprint mismatch' 'expected only the primary key' listing_case "$listing_other"
expect_fail 'reject an extra key in the keyring' 'found 2 key' listing_case "$listing_two_keys"
expect_fail 'reject a revoked primary key' 'revoked, expired' listing_case "$listing_revoked"
expect_pass 'accept a valid signing subkey' listing_case "$listing_signing_subkey"
expect_output 'list the valid signing subkey' "^$subkey_fingerprint\$"
expect_pass 'ignore a revoked signing subkey' listing_case "$listing_revoked_subkey"
if grep -q "$subkey_fingerprint" "$scratch/stdout"; then
  report fail 'omit the revoked signing subkey' 'revoked subkey listed'
else
  report ok 'omit the revoked signing subkey'
fi

#
# mise bootstrap with stubbed downloads, GnuPG and installer.
#
printf '# mise bootstrap\n'
bootstrap_root=$scratch/bootstrap
mkdir -p "$bootstrap_root/tmp" "$bootstrap_root/bin"
fake_mise=$bootstrap_root/fake-mise
# The fake binary records each run, so a test can see whether it ran.
# shellcheck disable=SC2016 # The fake binary expands its own variables.
printf '#!/bin/sh\n: >"$FIXTURE_MISE_RAN"\necho "${FIXTURE_MISE_VERSION:-2026.12.9 linux-arm64 (2026-12-15)}"\n' >"$fake_mise"
chmod 0755 "$fake_mise"
fake_mise_digest=$(sha256sum <"$fake_mise")
fake_mise_digest=${fake_mise_digest%% *}
fake_installer=$bootstrap_root/installer.sh
cat >"$fake_installer" <<'EOF'
#!/bin/sh
set -eu
current_version="v2026.12.9"
[ -z "${FIXTURE_INSTALLER_FAIL-}" ] || exit 1
[ -n "${FIXTURE_NO_SELECTION-}" ] || echo "mise: selected 2026.12.9 (minimum release age: 24h)" >&2
cp "$FIXTURE_MISE" "$MISE_INSTALL_PATH"
chmod 755 "$MISE_INSTALL_PATH"
EOF
export FIXTURE_MISE=$fake_mise
export FIXTURE_MISE_RAN=$bootstrap_root/ran
install_path=$bootstrap_root/bin/mise
fixture_recv_status=0
fixture_listing=$listing_good
fixture_curl_fail=''
fixture_installer_status=$status_good
fixture_installer_gpg=0
fixture_shasums="$fake_mise_digest  ./mise-v2026.12.9-linux-arm64
$(printf '%064d' 0)  ./mise-v2026.12.9-linux-arm64.tar.gz"
fixture_shasums_status=$status_good
fixture_stat='0:0 755'

# The stubs below replace commands that the sourced setup.sh functions call.
# shellcheck disable=SC2329
curl() {
  local output='' url=''
  while (($#)); do
    case $1 in
      --output)
        output=$2
        shift
        ;;
      https://*) url=$1 ;;
    esac
    shift
  done
  if [[ -n $fixture_curl_fail && $url == *"$fixture_curl_fail"* ]]; then return 22; fi
  : >"$output"
}

# shellcheck disable=SC2329
gpg() {
  local status='' output='' input='' mode=''
  while (($#)); do
    case $1 in
      --status-file)
        status=$2
        shift
        ;;
      --output)
        output=$2
        shift
        ;;
      --homedir | --keyserver) shift ;;
      --recv-keys) mode=recv ;;
      --list-keys) mode=list ;;
      --decrypt) mode=decrypt ;;
    esac
    input=$1
    shift
  done
  case $mode in
    recv) return "$fixture_recv_status" ;;
    list) printf '%s\n' "$fixture_listing" ;;
    decrypt)
      case $input in
        *install.sh.sig)
          cp "$fake_installer" "$output"
          printf '%s\n' "$fixture_installer_status" >"$status"
          return "$fixture_installer_gpg"
          ;;
        *SHASUMS256.asc)
          printf '%s\n' "$fixture_shasums" >"$output"
          printf '%s\n' "$fixture_shasums_status" >"$status"
          ;;
      esac
      ;;
  esac
}

# shellcheck disable=SC2329
gpgconf() { :; }

# shellcheck disable=SC2329
stat() {
  if [[ $# == 4 && $2 == '%u:%g %a' && $4 == "$install_path" ]]; then
    printf '%s\n' "$fixture_stat"
  else
    command stat "$@"
  fi
}

bootstrap_case() {
  export TMPDIR=$bootstrap_root/tmp
  rm -f -- "$install_path" "$FIXTURE_MISE_RAN"
  bootstrap_mise arm64 "$install_path"
}
key_failure() {
  fixture_recv_status=2
  bootstrap_case
}
fingerprint_mismatch() {
  fixture_listing=$listing_other
  bootstrap_case
}
installer_download_failure() {
  fixture_curl_fail=install.sh.sig
  bootstrap_case
}
installer_bad_signature() {
  fixture_installer_status=$status_bad
  fixture_installer_gpg=1
  bootstrap_case
}
installer_other_signer() {
  fixture_installer_status=$status_other_signer
  bootstrap_case
}
installer_subkey_not_in_keyring() {
  fixture_installer_status=$status_subkey
  bootstrap_case
}
installer_failure() {
  export FIXTURE_INSTALLER_FAIL=1
  bootstrap_case
}
checksum_download_failure() {
  fixture_curl_fail=SHASUMS256.asc
  bootstrap_case
}
checksum_bad_signature() {
  fixture_shasums_status=$status_bad
  bootstrap_case
}
digest_mismatch() {
  fixture_shasums="$(printf '%064d' 1)  ./mise-v2026.12.9-linux-arm64"
  bootstrap_case
}
digest_missing() {
  fixture_shasums="$fake_mise_digest  ./mise-v2026.12.9-linux-x64"
  bootstrap_case
}
wrong_owner() {
  fixture_stat='1000:1000 755'
  bootstrap_case
}
wrong_platform() {
  export FIXTURE_MISE_VERSION='2026.12.9 linux-x64 (2026-12-15)'
  bootstrap_case
}
wrong_release() {
  export FIXTURE_MISE_VERSION='2026.12.8 linux-arm64 (2026-12-14)'
  bootstrap_case
}
no_selection() {
  export FIXTURE_NO_SELECTION=1
  bootstrap_case
}
existing_install() {
  export TMPDIR=$bootstrap_root/tmp
  cp "$fake_mise" "$install_path"
  bootstrap_mise arm64 "$install_path"
}

expect_pass 'install mise after authenticating the installer and digest' bootstrap_case
if grep -q 'checksums embedded in the signed installer' "$scratch/stderr" &&
  grep -q "signed SHA-256 $fake_mise_digest" "$scratch/stderr"; then
  report ok 'log the checksum source and the signed digest'
else
  report fail 'log the checksum source and the signed digest' 'missing log line'
fi
if [[ -e $FIXTURE_MISE_RAN ]]; then
  report ok 'run the binary after its signed digest matches'
else
  report fail 'run the binary after its signed digest matches' 'the binary did not run'
fi
expect_fail 'fail when the release key cannot be retrieved' 'could not retrieve release key' key_failure
expect_fail 'fail on a release key fingerprint mismatch' 'unexpected release key' fingerprint_mismatch
expect_fail 'fail when the signed installer cannot be downloaded' 'download failed: .*install.sh.sig' installer_download_failure
expect_fail 'fail on a bad installer signature' 'installer: signature verification failed.*BADSIG' installer_bad_signature
expect_fail 'fail on an untrusted installer signer' 'installer: signature verification failed' installer_other_signer
expect_fail 'fail on a signer that is not a usable key' 'not a usable signing key' installer_subkey_not_in_keyring
expect_fail 'fail when the authenticated installer fails' 'authenticated installer failed' installer_failure
expect_fail 'fail when the signed checksums cannot be downloaded' 'download failed: .*SHASUMS256.asc' checksum_download_failure
expect_fail 'fail on a bad release checksum signature' 'release checksums: signature verification failed' checksum_bad_signature
expect_fail 'fail on an installed binary digest mismatch' 'but the signed release digest is' digest_mismatch
if [[ -e $FIXTURE_MISE_RAN ]]; then
  report fail 'never run a binary that fails its signed digest' 'the binary ran'
else
  report ok 'never run a binary that fails its signed digest'
fi
expect_fail 'fail when the signed checksums omit the platform' 'do not list mise-v2026.12.9-linux-arm64' digest_missing
expect_fail 'fail unless root owns the installed binary' 'expected root:root mode 755' wrong_owner
expect_fail 'fail on a binary for another platform' 'unexpected mise version output' wrong_platform
expect_fail 'fail on a binary that reports another release' 'unexpected mise version output' wrong_release
expect_fail 'fail when the installer reports no selected release' 'did not report exactly one selected release' no_selection
expect_fail 'refuse to replace an existing mise' 'already exists' existing_install
if [[ -z $(find "$bootstrap_root/tmp" -mindepth 1 -print -quit) ]]; then
  report ok 'remove temporary files and GnuPG state after success and failure'
else
  report fail 'remove temporary files and GnuPG state after success and failure' 'leftover files'
fi
unset -f curl gpg gpgconf stat

#
# Lockfile, configuration and installation policy.
#
printf '# mise tool policy\n'
home=/home/developer
installs=$home/.local/share/mise/installs
lockfile=$scratch/mise.lock
cat >"$lockfile" <<'EOF'
# @generated - this file is auto-generated by `mise lock` https://mise.jdx.dev/dev-tools/mise-lock.html
lockfile_version = 5

[[tools.atuin]]
version = "18.28.0"
backend = "aqua:atuinsh/atuin"
specifiers = ["latest"]

[tools.atuin."platforms.linux-arm64"]
checksum = "sha256:a913dc6c1bc365b0de1f846908eb53a722ea81b2a9e7f326865a0e4d17af8430"
url = "https://github.com/atuinsh/atuin/releases/download/v18.28.0/atuin-aarch64-unknown-linux-gnu.tar.gz"
provenance = "github-attestations"

[[tools.bat]]
version = "0.27.0"
backend = "aqua:sharkdp/bat"
specifiers = ["latest"]

[tools.bat."platforms.linux-arm64"]
checksum = "sha256:42227d776ba1ee48f7f66d666264e36fbfcb826104bea565b740a6240727635e"
url = "https://github.com/sharkdp/bat/releases/download/v0.27.0/bat-v0.27.0-aarch64-unknown-linux-gnu.tar.gz"

[[tools.btop]]
version = "1.4.8"
backend = "aqua:aristocratos/btop"
specifiers = ["latest"]

[tools.btop."platforms.linux-arm64"]
checksum = "sha256:95328e26ab08f42033af26628e2d169206a5a420f35669ce17459ef85114c14c"
url = "https://github.com/aristocratos/btop/releases/download/v1.4.8/btop-aarch64-unknown-linux-musl.tar.gz"

[[tools.delta]]
version = "0.24.0"
backend = "aqua:dandavison/delta"
specifiers = ["latest"]

[tools.delta."platforms.linux-arm64"]
checksum = "sha256:99ee3d12dc6fb5d3c13b6ffbef4f7f877dc98d3479e702afb82c5bf75c9ff736"
url = "https://github.com/dandavison/delta/releases/download/0.24.0/delta-0.24.0-aarch64-unknown-linux-gnu.tar.gz"

[[tools.eza]]
version = "0.23.5"
backend = "aqua:eza-community/eza"
specifiers = ["latest"]

[[tools.fd]]
version = "10.5.2"
backend = "aqua:sharkdp/fd"
specifiers = ["latest"]

[[tools.fzf]]
version = "0.76.0"
backend = "aqua:junegunn/fzf"
specifiers = ["latest"]

[[tools.github-cli]]
version = "2.108.0"
backend = "aqua:cli/cli"
specifiers = ["latest"]

[[tools.go]]
version = "1.27.5"
backend = "core:go"
specifiers = ["latest"]

[tools.go."platforms.linux-arm64"]
checksum = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
url = "https://dl.google.com/go/go1.27.5.linux-arm64.tar.gz"

[[tools.lazydocker]]
version = "0.25.2"
backend = "aqua:jesseduffield/lazydocker"
specifiers = ["latest"]

[tools.lazydocker."platforms.linux-arm64"]
checksum = "sha256:005c38b685aaa557e7d646d83a3dadb5024340eeed8c6a2e1949eee6f530de23"
url = "https://github.com/jesseduffield/lazydocker/releases/download/v0.25.2/lazydocker_0.25.2_Linux_arm64.tar.gz"

[[tools.node]]
version = "26.15.0"
backend = "core:node"
specifiers = ["lts"]

[tools.node."platforms.linux-arm64"]
checksum = "sha256:2222222222222222222222222222222222222222222222222222222222222222"
url = "https://nodejs.org/dist/v26.15.0/node-v26.15.0-linux-arm64.tar.gz"

[[tools.python]]
version = "3.14.4"
backend = "core:python"
specifiers = ["3.14"]

[tools.python."platforms.linux-arm64"]
checksum = "sha256:3333333333333333333333333333333333333333333333333333333333333333"
url = "https://github.com/astral-sh/python-build-standalone/releases/download/20261210/cpython-3.14.4+20261210-aarch64-unknown-linux-gnu-install_only_stripped.tar.gz"
provenance = "github-attestations"

[[tools.python]]
version = "3.15.3"
backend = "core:python"
specifiers = ["latest"]

[tools.python."platforms.linux-arm64"]
checksum = "sha256:4444444444444444444444444444444444444444444444444444444444444444"
url = "https://github.com/astral-sh/python-build-standalone/releases/download/20261210/cpython-3.15.3+20261210-aarch64-unknown-linux-gnu-install_only_stripped.tar.gz"
provenance = "github-attestations"

[[tools.rust]]
version = "stable"
backend = "core:rust"
specifiers = ["stable"]
options = { components = "rust-analyzer,rust-src,llvm-tools", profile = "default" }

[[tools.uv]]
version = "0.13.17"
backend = "aqua:astral-sh/uv"
specifiers = ["latest"]

[tools.uv."platforms.linux-arm64"]
checksum = "sha256:2eefc2d3869caf3d37b709ac7c06b5edf41fedae286a0c0d98f62ee20f8980b4"
url = "https://github.com/astral-sh/uv/releases/download/0.13.17/uv-aarch64-unknown-linux-gnu.tar.gz"
provenance = "github-attestations"

[[tools.vivid]]
version = "0.11.1"
backend = "aqua:sharkdp/vivid"
specifiers = ["latest"]

[[tools.zoxide]]
version = "0.11.0"
backend = "aqua:ajeetdsouza/zoxide"
specifiers = ["latest"]

[tools.zoxide."platforms.linux-arm64"]
checksum = "sha256:e45793bd38b9ef8aedfda080180a8e34a34ff09a66b0c01f4c610d7ef0ee1bf5"
url = "https://github.com/ajeetdsouza/zoxide/releases/download/v0.11.0/zoxide-0.11.0-aarch64-unknown-linux-musl.tar.gz"
checksum_source = "mise-versions"
EOF

# The image manifest and a lockfile in mise's format, read as the build reads them.
documents=$(python3 -I -c "$toml_documents_json" packages/mise.toml "$lockfile")
installed_from() {
  jq -c --arg installs "$installs" --arg config "$home/.config/mise/config.toml" '
    .lock.tools | with_entries(.key as $tool | .value |= map({
      version, requested_version: .specifiers[0], install_path: ($installs + "/" + $tool + "/" + .version),
      installed: true, active: true, source: {type: "mise.toml", path: $config}
    }))
  ' <<<"$1"
}
installed=$(installed_from "$documents")
coincident=$(jq -c '.lock.tools.python = [.lock.tools.python[1] | .version = "3.14.4" | .specifiers = ["latest", "3.14"]]' <<<"$documents")

rows_case() {
  local changed_documents=$documents changed_installed=$installed
  if [[ -n ${1-} ]]; then changed_documents=$(jq -c "$1" <<<"$documents"); fi
  if [[ -n ${2-} ]]; then
    changed_installed=$(jq -c "$2" <<<"$(installed_from "$changed_documents")")
  else
    changed_installed=$(installed_from "$changed_documents")
  fi
  mise_tool_rows "$changed_documents" "$changed_installed" "$home"
}
coincident_case() { mise_tool_rows "$coincident" "$(installed_from "$coincident")" "$home"; }
malformed_case() { mise_tool_rows "$(jq -c "$1" <<<"$documents")" "$installed" "$home"; }
expect_row_count() {
  local name=$1 expected=$2 actual
  actual=$(awk 'END { print NR }' "$scratch/stdout")
  if [[ $actual == "$expected" ]]; then
    report ok "$name"
  else
    report fail "$name" "expected $expected rows, got $actual"
  fi
}

expect_pass 'accept the manifest with distinct Python versions' rows_case
expect_output 'select Python latest as the default' $'^python\t3\\.15\\.3\tlatest\tdefault\t'
expect_output 'keep Python 3.14 as the secondary version' $'^python\t3\\.14\\.4\t3\\.14\tsecondary\t'
expect_output 'accept the Rust stable channel' $'^rust\tstable\tstable\tdefault\t'
expect_output 'keep the canonical github-cli installation key' $'^github-cli\t2\\.108\\.0\tlatest\tdefault\t'
expect_row_count 'list 17 installations for distinct Python resolutions' 17
expected_names=$'atuin\nbat\nbtop\ndelta\neza\nfd\nfzf\ngithub-cli\ngo\nlazydocker\nnode\npython\nrust\nuv\nvivid\nzoxide'
if [[ $(cut -f1 "$scratch/stdout" | sort -u) == "$expected_names" ]]; then
  report ok 'list the 16 approved tool names'
else
  report fail 'list the 16 approved tool names' 'unexpected tool names'
fi
# Rows name the installation only, so no log line can read as integrity evidence.
if awk -F '\t' 'NF != 5 { exit 1 }' "$scratch/stdout"; then
  report ok 'report no artifact or integrity claim in tool rows'
else
  report fail 'report no artifact or integrity claim in tool rows' 'unexpected row fields'
fi
# mise owns artifact verification. Lockfile records that it writes without a
# published digest, attestation or URL are valid for every tool.
expect_pass 'accept a lockfile with no platform artifact records' \
  rows_case '.lock.tools |= map_values(map(with_entries(select(.key | startswith("platforms.") | not))))'
expect_pass 'accept a checksum that mise computed locally' \
  rows_case '.lock.tools.bat[0]["platforms.linux-arm64"].checksum = "blake3:\("a" * 64)"'
expect_pass 'accept an artifact record without a checksum or URL' \
  rows_case '.lock.tools.btop[0]["platforms.linux-arm64"] |= del(.checksum, .url)'
expect_pass 'accept Python without a recorded provenance field' \
  rows_case 'del(.lock.tools.python[]["platforms.linux-arm64"].provenance)'
expect_pass 'accept a digest without a recorded checksum source' \
  rows_case 'del(.lock.tools.zoxide[0]["platforms.linux-arm64"].checksum_source)'
expect_pass 'share one Python installation for coincident requests' coincident_case
expect_output 'bind both Python requests to the shared default' $'^python\t3\\.14\\.4\tlatest,3\\.14\tdefault\t'
expect_row_count 'list 16 installations for coincident Python resolutions' 16
expect_fail 'reject Python requests in the wrong order' 'configured requests' \
  rows_case '.config.tools.python = ["3.14", "latest"]'
expect_fail 'reject a Python 3.14 request bound to another minor' 'does not satisfy' \
  rows_case '.lock.tools.python[0].version = "3.15.1"'
expect_fail 'reject a latest Python older than 3.14' 'older version than the 3.14 request' \
  rows_case '.lock.tools.python[1].version = "3.13.9"'
expect_fail 'reject a Python request bound twice' 'the lockfile binds' \
  rows_case '.lock.tools.python[0].specifiers = ["3.14", "latest"]'
expect_fail 'reject a numbered Rust toolchain for the stable request' 'does not satisfy stable' \
  rows_case '.lock.tools.rust[0].version = "1.100.1"'
expect_fail 'reject changed Rust components' 'rust: expected the default profile' \
  rows_case '.config.tools.rust.components = ["rust-src"]'
expect_fail 'reject an odd Node.js major for the LTS request' 'does not satisfy lts' \
  rows_case '.lock.tools.node[0].version = "25.9.0"'
expect_fail 'reject a tool missing from the lockfile' 'locked tools' \
  rows_case 'del(.lock.tools.lazydocker)'
expect_fail 'reject the gh alias in place of the canonical lockfile key' 'locked tools' \
  rows_case '.lock.tools |= (.gh = .["github-cli"] | del(.["github-cli"]))'
expect_fail 'reject a malformed lockfile entry' 'go: invalid global lockfile entries' \
  malformed_case '.lock.tools.go[0].specifiers = "latest"'
expect_fail 'reject an extra configured tool' 'configured tools' \
  rows_case '.config.tools.jq = "latest"'
expect_fail 'reject a configured tool missing from the manifest' 'configured tools' \
  rows_case 'del(.config.tools.eza)'
expect_fail 'reject an extra installed tool' 'installed current tools' \
  rows_case '' '.gh = .["github-cli"]'
expect_fail 'reject a missing installed github-cli key' 'installed current tools' \
  rows_case '' 'del(.["github-cli"])'
expect_fail 'reject a different github-cli request in the manifest' 'github-cli: configured requests' \
  rows_case '.config.tools["github-cli"] = "2.108"'
expect_fail 'reject a github-cli selection for an unbound request' 'is selected for' \
  rows_case '' '.["github-cli"][0].requested_version = "2.108"'
expect_fail 'reject a CLI tool installed at another version' 'differ from locked' \
  rows_case '' '.uv[0].version = "0.13.16"'
expect_fail 'reject an inactive installation' 'is not installed and active' \
  rows_case '' '.atuin[0].active = false'
expect_fail 'reject a tool selected by another config' 'is not selected by' \
  rows_case '' '.btop[0].source.path = "/home/developer/project/mise.toml"'
expect_fail 'reject an install path outside the mise data directory' 'unexpected install path' \
  rows_case '' '.bat[0].install_path = "/usr/local/bat"'
expect_fail 'reject a selection for an unbound request' 'is selected for' \
  rows_case '' '.zoxide[0].requested_version = "0.11"'

write_tool() {
  printf '#!/bin/sh\n%s\n' "$2" >"$1"
  chmod 0755 "$1"
}

printf '# system MC and Perl checks\n'
system_tools_case() {
  local system_bin=$scratch/system-bin system_prefix tools_stage fixture_stage fixture_loop
  local system_loop='for executable in /usr/bin/mc /usr/bin/perl;'
  local eval_probe=$'printf "evaluated invalid tools stage\\n"\n'
  rm -rf -- "$system_bin"
  mkdir -p "$system_bin"
  # shellcheck disable=SC2016 # The fixture scripts expand their own arguments.
  {
    write_tool "$system_bin/mc" \
      'test "$1" = --version && test "$(printenv TERM)" = dumb && echo "GNU Midnight Commander"'
    write_tool "$system_bin/perl" \
      'test "$1" = --version && printf "This is perl (TERM=%s)\n" "$(printenv TERM || printf "<unset>")"'
  }
  export TERM=fixture-terminal
  case ${1-} in
    unset_term) unset TERM ;;
    empty_term) export TERM= ;;
    missing_mc) rm -- "$system_bin/mc" ;;
    non_executable_perl) chmod 0644 "$system_bin/perl" ;;
    mc_version_failure) write_tool "$system_bin/mc" 'exit 7' ;;
    perl_version_failure) write_tool "$system_bin/perl" 'exit 7' ;;
    missing_stage) unset -f setup_tools ;;
  esac
  tools_stage=$(declare -f setup_tools) || die 'System tools fixture: could not read setup_tools.'
  printf -v system_prefix '%q/' "$system_bin"
  fixture_loop="for executable in ${system_prefix}mc ${system_prefix}perl;"
  if [[ ${1-} == missing_system_paths ]]; then
    tools_stage=$eval_probe${tools_stage/"$system_loop"/"$fixture_loop"}
  fi
  # Redirect only the known loop and reject unexpected absolute system paths.
  [[ $tools_stage == *"$system_loop"* ]] || die 'System tools fixture: expected both fixed paths in the setup_tools loop.'
  fixture_stage=${tools_stage/"$system_loop"/"$fixture_loop"}
  case ${1-} in
    incomplete_redirection)
      fixture_stage=$eval_probe${fixture_stage/"${system_prefix}perl"/"${system_prefix}missing-perl"}
      ;;
    remaining_host_path)
      fixture_stage=$eval_probe$fixture_stage$'\n# Unredirected /usr/bin/perl'
      ;;
  esac
  [[ $fixture_stage == *"$fixture_loop"* && $fixture_stage != *'/usr/bin/'* ]] ||
    die 'System tools fixture: unsafe MC or Perl path after redirection.'

  # shellcheck disable=SC2329 # The tools stage calls these functions.
  {
    dpkg() { printf 'arm64\n'; }
    bootstrap_mise() { printf 'mock mise bootstrap (TERM=%s)\n' "$(printenv TERM || printf '<unset>')"; }
  }
  eval "$fixture_stage" || die 'System tools fixture: could not define the redirected tools stage.'
  setup_tools arm64
}

expect_system_tools_success() {
  local name=$1 expected_term=$3 expected_output
  run_case system_tools_case "$2"
  printf -v expected_output 'GNU Midnight Commander\nThis is perl (TERM=%s)\nmock mise bootstrap (TERM=%s)' \
    "$expected_term" "$expected_term"
  if ((case_status != 0)); then
    report fail "$name" "exited with $case_status"
  elif [[ $(<"$scratch/stdout") != "$expected_output" ]]; then
    report fail "$name" 'unexpected tool output or TERM environment'
  else
    report ok "$name"
  fi
}

expect_system_tools_failure() {
  local name=$1
  expect_fail "$name" "$2" system_tools_case "$3"
  if grep -Eq '^(evaluated invalid tools stage$|mock mise bootstrap )' "$scratch/stdout"; then
    report fail "$name" 'evaluated an invalid definition or reached mise bootstrap'
  fi
}

expect_system_tools_success 'check system tools with TERM unset' unset_term '<unset>'
expect_system_tools_success 'check system tools with TERM empty' empty_term ''
expect_system_tools_success 'preserve inherited TERM for Perl and mise bootstrap' inherited_term fixture-terminal
expect_system_tools_failure 'reject a missing system MC' 'Expected an executable at .*/mc' missing_mc
expect_system_tools_failure 'reject a non-executable system Perl' 'Expected an executable at .*/perl' non_executable_perl
expect_system_tools_failure 'fail when the MC version command fails' '/mc --version failed' mc_version_failure
expect_system_tools_failure 'fail when the Perl version command fails' '/perl --version failed' perl_version_failure
expect_system_tools_failure 'reject an unavailable tools stage definition' 'could not read setup_tools' missing_stage
expect_system_tools_failure 'reject a definition without the expected system paths' 'expected both fixed paths' missing_system_paths
expect_system_tools_failure 'reject incomplete fixture path redirection' 'unsafe MC or Perl path' incomplete_redirection
expect_system_tools_failure 'reject a remaining system path' 'unsafe MC or Perl path' remaining_host_path

#
# Installed files, executables and default selections.
#
printf '# installed files and executables\n'
fs_home=$scratch/fs/home/developer
fs_installs=$fs_home/.local/share/mise/installs
rust_host=aarch64-unknown-linux-gnu
toolchain=$fs_home/.rustup/toolchains/stable-$rust_host

# Recreate the fixture home so that no case sees another case's changes.
build_tool_tree() {
  rm -rf -- "$scratch/fs"
  mkdir -p "$fs_installs/bat/0.27.0/bin" "$fs_installs/btop/1.4.8/btop/bin" "$fs_installs/btop/1.4.8/btop/themes" \
    "$fs_installs/eza/0.23.5" "$fs_installs/fd/10.5.2" "$fs_installs/fzf/0.76.0" \
    "$fs_installs/github-cli/2.108.0/bin" "$fs_installs/vivid/0.11.1" \
    "$fs_installs/uv/0.13.17" "$fs_installs/python/3.15.3/bin" "$fs_installs/python/3.14.4/bin" "$fs_installs/rust" \
    "$fs_home/.cargo/bin" "$fs_home/.local/bin" "$toolchain/bin" "$scratch/fs/system"
  # shellcheck disable=SC2016 # The fixture scripts expand their own variables.
  write_tool "$fs_installs/bat/0.27.0/bin/bat" \
    'case $1 in --version) echo "bat ${FAKE_BAT_VERSION:-0.27.0} (979ba22)";; --list-*) echo Default;; esac'
  write_tool "$fs_installs/btop/1.4.8/btop/bin/btop" 'printf "btop version: \033[1m1.4.8\033[0m\nCompiled with: g++\n"'
  : >"$fs_installs/btop/1.4.8/btop/themes/default.theme"
  # shellcheck disable=SC2016 # The fixture scripts expand their own variables.
  {
    write_tool "$fs_installs/eza/0.23.5/eza" 'test "$1" = --version || exit 1
printf "%s\n" "$FAKE_EZA_OUTPUT"
exit "$FAKE_EZA_STATUS"'
    write_tool "$fs_installs/fd/10.5.2/fd" 'test "$1" = --version && echo "fd 10.5.2"'
    write_tool "$fs_installs/fzf/0.76.0/fzf" 'test "$1" = --version && echo "0.76.0 (abcdef0)"'
    write_tool "$fs_installs/github-cli/2.108.0/bin/gh" \
      'test "$1" = --version && printf "%s\n" "gh version 2.108.0 (2026-12-01)" "https://github.com/cli/cli/releases/tag/v2.108.0"'
    write_tool "$fs_installs/vivid/0.11.1/vivid" 'test "$1" = --version && echo "vivid 0.11.1"'
  }
  write_tool "$fs_installs/uv/0.13.17/uv" 'echo "uv 0.13.17 (9f1c2b7 2026-12-16)"'
  write_tool "$fs_installs/uv/0.13.17/uvx" 'echo "uv 0.13.17 (9f1c2b7 2026-12-16)"'
  for version in 3.15.3 3.14.4; do
    for command in python python3 pip; do write_tool "$fs_installs/python/$version/bin/$command" 'exit 0'; done
  done
  write_tool "$scratch/fs/system/bat" 'echo "bat 0.27.0 (979ba22)"'
  write_tool "$fs_home/.cargo/bin/rustup" "case \"\$1 \$2\" in
  'show active-toolchain') echo \"\${FAKE_ACTIVE_TOOLCHAIN:-stable-$rust_host} (environment override by RUSTUP_TOOLCHAIN)\" ;;
  'component list') printf '%s-$rust_host\n' rustc cargo rust-std rust-docs rustfmt clippy rust-analyzer rust-src llvm-tools-preview ;;
  'which --toolchain') echo \"$toolchain/bin/\$4\" ;;
esac"
  for command in rustc cargo; do write_tool "$fs_home/.cargo/bin/$command" 'exit 0'; done
  for command in rustc cargo rustdoc; do write_tool "$toolchain/bin/$command" 'echo "rustc 1.100.1 (17067e9ac 2026-11-26)"'; done
  ln -s "$fs_home/.cargo/bin" "$fs_installs/rust/stable"
}
build_tool_tree
fs_owner=$(command stat -c '%u:%g' -- "$fs_home")
fixture_tool=''
fixture_version=''
fixture_default=''

fixture_path() {
  local candidate
  for candidate in "$fs_installs/$1/$2/$3" "$fs_installs/$1/$2/bin/$3" "$fs_installs/$1/$2/$1/bin/$3"; do
    if [[ -f $candidate ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# mise, as the tool checks call it, resolving names from the fixture tree.
# shellcheck disable=SC2329
mise() {
  local command
  case $1 in
    which)
      if [[ ${3-} == --tool ]]; then
        fixture_path "${4%@*}" "${4#*@}" "$2"
      elif [[ -n $fixture_default ]]; then
        printf '%s\n' "$fixture_default"
      else
        fixture_path "$fixture_tool" "$fixture_version" "$2"
      fi
      ;;
    exec)
      command=$3
      shift 3
      if [[ $command != /* ]]; then command=$(mise which "$command"); fi
      "$command" "$@"
      ;;
    *) return 1 ;;
  esac
}

# Run the command as the current user, without the account and environment.
# shellcheck disable=SC2329
run_in_development_home() {
  shift 2
  while [[ $# -gt 0 && $1 == *=* ]]; do shift; done
  "$@"
}

tool_owner=$fs_owner
fresh() {
  build_tool_tree
  "$@"
}
tool_case() {
  fixture_tool=$1
  fixture_version=$2
  verify_tool_installation developer "$fs_home" "$tool_owner" "$rust_host" \
    "$1"$'\t'"$2"$'\t'"$3"$'\t'"$4"$'\t'"$fs_installs/$1/$2"
}
bat_fallback() {
  fixture_default=$scratch/fs/system/bat
  tool_case bat 0.27.0 latest default
}
bat_escape() {
  ln -sf "$scratch/fs/system/bat" "$fs_installs/bat/0.27.0/bin/bat"
  tool_case bat 0.27.0 latest default
}
bat_version() {
  export FAKE_BAT_VERSION=0.26.0
  tool_case bat 0.27.0 latest default
}
bat_owner() {
  tool_owner=0:0
  tool_case bat 0.27.0 latest default
}
btop_themes() {
  rm -f -- "$fs_installs/btop/1.4.8/btop/themes/default.theme"
  tool_case btop 1.4.8 latest default
}
python_default() {
  fixture_default=$fs_installs/python/3.14.4/bin/python
  tool_case python 3.15.3 latest default
}
python_linked() {
  mv "$fs_installs/python/3.14.4" "$fs_home/.local/python-3.14.4"
  ln -s "$fs_home/.local/python-3.14.4" "$fs_installs/python/3.14.4"
  tool_case python 3.14.4 3.14 secondary
}
rust_channel() {
  export FAKE_ACTIVE_TOOLCHAIN=1.100.1-$rust_host
  tool_case rust stable stable default
}
rust_link() {
  ln -sfn "$fs_home/.local/bin" "$fs_installs/rust/stable"
  tool_case rust stable stable default
}
rust_component() {
  write_tool "$fs_home/.cargo/bin/rustup" "case \"\$1 \$2\" in
  'show active-toolchain') echo stable-$rust_host ;;
  'component list') printf '%s\n' rustc cargo rust-std rust-docs rustfmt clippy rust-src llvm-tools ;;
esac"
  tool_case rust stable stable default
}
uv_missing_uvx() {
  rm -f -- "$fs_installs/uv/0.13.17/uvx"
  tool_case uv 0.13.17 latest default
}

github_cli_wrong_executable() {
  mv -- "$fs_installs/github-cli/2.108.0/bin/gh" "$fs_installs/github-cli/2.108.0/bin/github-cli"
  tool_case github-cli 2.108.0 latest default
}

eza_output=$'eza eza - A modern, maintained replacement for ls\nv0.23.5 [+git]\nhttps://github.com/eza-community/eza'
eza_case() {
  FAKE_EZA_OUTPUT=$1 FAKE_EZA_STATUS=${2:-0} tool_case eza 0.23.5 latest default
}
eza_long_output() {
  local preview_line
  printf -v preview_line '%-160s' "${eza_output##*$'\n'}"$'\r'
  eza_case "${eza_output%%$'\n'*}"$'\nv0.23.50 [+git]\n'"${preview_line}omitted-line-tail"$'\nextra-banner-line'
}

expect_pass 'accept bat with its embedded assets' fresh tool_case bat 0.27.0 latest default
# The log reports the checks that ran, not artifact authenticity.
if grep -Fxq "setup: mise for developer: bat@0.27.0: verified default request latest at $fs_installs/bat/0.27.0" \
  "$scratch/stderr" && ! grep -Eiq 'sha-?(256|512)|digest|checksum|attest|provenance|signature|authentic' "$scratch/stderr"; then
  report ok 'log the installation check without an integrity claim'
else
  report fail 'log the installation check without an integrity claim' 'unexpected log line'
fi
expect_pass 'accept btop with its distributed themes' fresh tool_case btop 1.4.8 latest default
expect_pass 'accept the upstream eza banner with a double prefix' fresh eza_case "$eza_output"
expect_pass 'accept eza with a single prefix' fresh eza_case "${eza_output#eza }"
expect_pass 'accept eza with the upstream no-Git feature marker' fresh eza_case "${eza_output/\[+git\]/[-git]}"
expect_pass 'accept eza with a different heading description' fresh eza_case "${eza_output/A modern, maintained replacement for ls/A directory listing tool}"
expect_pass 'accept eza with a different project URL' fresh eza_case "${eza_output/eza-community\/eza/example\/eza}"
expect_pass 'accept eza without a project URL' fresh eza_case "${eza_output%$'\n'*}"
expect_pass 'accept additional eza information after the version line' fresh eza_case "$eza_output"$'\nAdditional build information'
expect_pass 'accept the fd version line' fresh tool_case fd 10.5.2 latest default
expect_pass 'accept fzf with its release version and revision' fresh tool_case fzf 0.76.0 latest default
expect_pass 'resolve github-cli to gh and check the gh version line' fresh tool_case github-cli 2.108.0 latest default
expect_pass 'accept the vivid version line' fresh tool_case vivid 0.11.1 latest default
expect_fail 'reject github-cli without a gh executable' 'cannot locate gh' fresh github_cli_wrong_executable
expect_fail 'report the expected and observed eza versions' 'expected v0\.23\.5 on line 2.*v0\.23\.50' \
  fresh eza_case "${eza_output/v0.23.5/v0.23.50}"
expect_fail 'reject an eza version without the v prefix' 'reported' fresh eza_case "${eza_output/v0.23.5/0.23.5}"
expect_fail 'reject an unknown eza Git feature marker' 'reported' fresh eza_case "${eza_output/\[+git\]/[unknown]}"
expect_fail 'reject an eza version after a blank second line' 'reported' fresh eza_case "${eza_output/$'\n'/$'\n\n'}"
expect_fail 'reject a version after the eza footer' 'reported' fresh eza_case \
  "${eza_output%%$'\n'*}"$'\n'"${eza_output##*$'\n'}"$'\nv0.23.5 [+git]'
expect_fail 'report the eza header when the version line is missing' 'expected v0\.23\.5 on line 2.*eza' \
  fresh eza_case "${eza_output%%$'\n'*}"
expect_fail 'report the expected and observed eza versions in a long banner' 'expected v0\.23\.5 on line 2.*v0\.23\.50' \
  fresh eza_long_output
expect_stderr 'mark a truncated eza line and omitted extra lines' '...\n[more lines omitted]'
expect_stderr 'shell-quote control characters in the eza preview' 'https://github.com/eza-community/eza\r'
if grep -Eq 'omitted-line-tail|extra-banner-line' "$scratch/stderr"; then
  report fail 'bound the eza diagnostic preview' 'reported text beyond the preview limits'
else
  report ok 'bound the eza diagnostic preview'
fi
expect_fail 'reject a failed eza version command even with a matching banner' 'eza --version failed' fresh eza_case "$eza_output" 7
expect_pass 'accept uv and uvx from one installation' fresh tool_case uv 0.13.17 latest default
expect_pass 'accept the default Python' fresh tool_case python 3.15.3 latest default
expect_pass 'accept the secondary Python by explicit version' fresh tool_case python 3.14.4 3.14 secondary
expect_pass 'accept the Rust stable toolchain through the Cargo link' fresh tool_case rust stable stable default
expect_fail 'reject a default that falls back to a system executable' 'the default bat is' fresh bat_fallback
expect_fail 'reject an executable that links outside its installation' 'not a user-owned executable' fresh bat_escape
expect_fail 'keep the existing diagnostic for another bat version' "bat --version reported 'bat 0\.26\.0 \(979ba22\)'\." fresh bat_version
expect_fail 'reject files owned by another account' 'Unexpected ownership' fresh bat_owner
expect_fail 'reject btop without its distributed themes' 'themes are missing' fresh btop_themes
expect_fail 'reject a missing uvx executable' 'cannot locate uvx' fresh uv_missing_uvx
expect_fail 'reject a default Python other than latest' 'the default python is' fresh python_default
expect_fail 'reject a linked Python installation' 'installation is not a directory' fresh python_linked
expect_fail 'reject a numbered toolchain for Rust stable' 'expected the active Rust toolchain stable-' fresh rust_channel
expect_fail 'reject a Rust link outside the Cargo bin directory' 'resolves to .* instead of' fresh rust_link
expect_fail 'reject a missing Rust component' 'missing Rust component rust-analyzer' fresh rust_component
unset -f mise run_in_development_home

#
# Global config and lockfile identity across dotfiles installation.
#
printf '# global config and lockfile state\n'
state_home=$scratch/state/home/developer
state_before=''
# Recreate the provisioned config and lockfile and record their state.
fresh_state() {
  rm -rf -- "$scratch/state"
  mkdir -p "$state_home/.config/mise"
  cp packages/mise.toml "$state_home/.config/mise/config.toml"
  cp "$lockfile" "$state_home/.config/mise/mise.lock"
  state_before=$(mise_state "$state_home")
  "$@"
}

state_unchanged() { [[ $(mise_state "$state_home") == "$state_before" ]]; }
state_changed_content() {
  printf '\n' >>"$state_home/.config/mise/mise.lock"
  state_unchanged || die 'the global lockfile was modified or replaced.'
}
state_replaced_file() {
  cp "$state_home/.config/mise/config.toml" "$scratch/state/config.toml"
  mv "$scratch/state/config.toml" "$state_home/.config/mise/config.toml"
  state_unchanged || die 'the global config was modified or replaced.'
}
state_missing_lockfile() {
  rm -f -- "$state_home/.config/mise/mise.lock"
  mise_state "$state_home"
}
state_linked_lockfile() {
  mv "$state_home/.config/mise/mise.lock" "$scratch/state/mise.lock"
  ln -s "$scratch/state/mise.lock" "$state_home/.config/mise/mise.lock"
  mise_state "$state_home"
}
state_owner() {
  stat() {
    if [[ ${!#} == "$state_home/.config/mise/mise.lock" ]]; then
      printf '0:0 1:1 644\n'
    else
      command stat "$@"
    fi
  }
  mise_state "$state_home"
}

expect_pass 'keep an unchanged config and lockfile' fresh_state state_unchanged
expect_fail 'detect a changed lockfile' 'modified or replaced' fresh_state state_changed_content
expect_fail 'detect a config replaced with the same content' 'modified or replaced' fresh_state state_replaced_file
expect_fail 'reject a missing lockfile' 'Expected a regular file at .*mise.lock' fresh_state state_missing_lockfile
expect_fail 'reject a linked lockfile' 'Expected a regular file at .*mise.lock' fresh_state state_linked_lockfile
expect_fail 'reject a lockfile owned by another account' 'Unexpected ownership for .*mise.lock' fresh_state state_owner

#
# Native verification settings, read in the shape of
# `mise settings ls --all --json-extended` from the image manifest.
#
printf '# native verification settings\n'
settings_json=$(jq -c --arg config "$home/.config/mise/config.toml" '
  def entries: with_entries(.value |= if type == "object" then entries else {value: ., source: $config} end);
  .config.settings | entries
  | .paranoid = {value: false} | .locked = {value: false} | .use_versions_host = {value: true}
' <<<"$documents")
settings_case() {
  local change=${1:-.}
  # shellcheck disable=SC2329 # verify_mise_settings runs mise through this function.
  run_in_development_home() { jq -c "$change" <<<"$settings_json"; }
  verify_mise_settings developer "$home"
}
manifest_defaults_case() {
  jq -e '.config.settings | (has("paranoid") or has("locked") or has("use_versions_host")) | not' <<<"$documents"
}

expect_pass 'accept the native verification settings of the manifest' settings_case
expect_pass 'leave paranoid mode, locked mode and the version service at their defaults' manifest_defaults_case
expect_fail 'reject disabled Python attestations' 'python.github_attestations: expected true' \
  settings_case '.python.github_attestations.value = false'
expect_fail 'reject disabled Node.js checksums' 'node.verify: expected true' settings_case '.node.verify.value = false'
expect_fail 'reject disabled Node.js signatures' 'node.gpg_verify: expected true' \
  settings_case '.node.gpg_verify.value = false'
expect_fail 'reject skipped Go checksums' 'go.skip_checksum: expected false' settings_case '.go.skip_checksum.value = true'
expect_fail 'reject a disabled lockfile' 'lockfile: expected true' settings_case '.lockfile.value = false'
expect_fail 'reject automatic installation' 'auto_install: expected false' settings_case '.auto_install.value = true'
expect_fail 'reject a verification setting from another config' 'node.gpg_verify must come from' \
  settings_case '.node.gpg_verify.source = "/home/developer/project/mise.toml"'
expect_fail 'reject a missing verification setting' 'python.github_attestations must come from' \
  settings_case 'del(.python.github_attestations)'

#
# Failure propagation from the native lock and install steps.
#
printf '# mise lock and install failures\n'
runtime_home=$scratch/runtime/home/developer
runtime_calls=$scratch/runtime-calls
runtime_case() {
  local lock_error=${1-} install_error=${2-}
  rm -rf -- "$scratch/runtime" "$runtime_calls"
  mkdir -p "$runtime_home"
  # Stand-ins for the account, the image architecture, the checks around the
  # native steps, and mise, which fails with the given native message.
  # shellcheck disable=SC2329 # setup_runtimes calls these functions.
  {
    development_home() { printf '%s\n' "$runtime_home"; }
    dpkg() { printf 'arm64\n'; }
    run_in_development_home() {
      shift 2
      while [[ $# -gt 0 && $1 == *=* ]]; do shift; done
      "$@"
    }
    verify_mise_settings() { printf 'verify settings\n' >>"$runtime_calls"; }
    verify_mise_tools() { printf 'verify tools\n' >>"$runtime_calls"; }
    mise() {
      local error=''
      printf 'mise %s\n' "$*" >>"$runtime_calls"
      case $1 in
        lock) error=$lock_error ;;
        install) error=$install_error ;;
      esac
      if [[ -n $error ]]; then
        printf 'mise ERROR %s\n' "$error" >&2
        return 1
      fi
    }
  }
  setup_runtimes developer packages/mise.toml
}
lock_failure() { runtime_case 'bat@0.27.0: checksum mismatch'; }
install_failure() { runtime_case '' 'python@3.15.3: GitHub attestation verification failed'; }
runtime_calls_are() {
  if [[ $(cat -- "$runtime_calls") == "$2" ]]; then report ok "$1"; else report fail "$1" 'unexpected mise calls'; fi
}

expect_pass 'lock, install and verify the tools in order' runtime_case
runtime_calls_are 'lock for the image platform before installing' \
  $'verify settings\nmise lock --global --platform linux-arm64\nmise install\nverify tools'
expect_fail 'stop the build when mise lock fails' 'could not resolve and lock the tools for linux-arm64' lock_failure
expect_stderr 'pass on the native lock error' 'mise ERROR bat@0.27.0: checksum mismatch'
runtime_calls_are 'install nothing after a failed lock' $'verify settings\nmise lock --global --platform linux-arm64'
expect_fail 'stop the build when mise install fails' 'tool installation failed' install_failure
expect_stderr 'pass on the native install error' 'mise ERROR python@3.15.3: GitHub attestation verification failed'
runtime_calls_are 'skip the installation checks after a failed install' \
  $'verify settings\nmise lock --global --platform linux-arm64\nmise install'

#
# Embedded Python programs and the version line parser.
#
printf '# embedded programs and parsers\n'
compile_python() { python3 -I -c 'import sys; compile(sys.argv[1], "<setup.sh>", "exec")' "$1"; }
expect_pass 'compile the Python SDK check' compile_python "$python_sdk_check"
expect_pass 'compile the TOML reader' compile_python "$toml_documents_json"
version_case() { version_output_names "$1" <<<"$2"; }
expect_pass 'match a plain version' version_case 18.28.0 'atuin 18.28.0'
expect_pass 'match a v-prefixed version' version_case 0.11.0 'zoxide v0.11.0'
expect_pass 'match a labelled version' version_case 0.25.2 $'Version: 0.25.2\nDate: 2026-04-19'
expect_pass 'match a colored version' version_case 1.4.8 $'btop version: \e[1m1.4.8\e[0m'
expect_pass 'match a version with build metadata' version_case 1.4.8 $'btop version: \e[1m1.4.8+0e4b1a7\e[0m'
expect_reject 'reject a longer version' version_case 1.4 'btop version: 1.4.8'
expect_reject 'reject another version' version_case 0.27.0 'bat 0.26.0 (979ba22)'
expect_reject 'ignore versions after the first line' version_case 1.4.8 $'btop\nversion 1.4.8'
digest_case() { signed_sha256 "$1" <<<"$2"; }
expect_pass 'select the bare binary digest' digest_case mise-v1.0.0-linux-x64 \
  "$(printf '%064d' 1)  ./mise-v1.0.0-linux-x64.tar.gz"$'\n'"$(printf '%064d' 2)  ./mise-v1.0.0-linux-x64"
expect_output 'skip the archive digest' "^$(printf '%064d' 2)\$"
expect_reject 'reject a duplicated digest' digest_case mise-v1.0.0-linux-x64 \
  "$(printf '%064d' 1)  ./mise-v1.0.0-linux-x64"$'\n'"$(printf '%064d' 2)  mise-v1.0.0-linux-x64"
expect_reject 'reject a malformed digest' digest_case mise-v1.0.0-linux-x64 'ABC  ./mise-v1.0.0-linux-x64'

printf '%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
