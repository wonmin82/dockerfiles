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
  mise_tool_rows "$changed_documents" "$changed_installed" linux-arm64 "$home"
}
coincident_case() { mise_tool_rows "$coincident" "$(installed_from "$coincident")" linux-arm64 "$home"; }

expect_pass 'accept the manifest with distinct Python versions' rows_case
expect_output 'select Python latest as the default' $'^python\t3\\.15\\.3\tlatest\tdefault\t'
expect_output 'keep Python 3.14 as the secondary version' $'^python\t3\\.14\\.4\t3\\.14\tsecondary\t'
expect_output 'record Python attestations' $'^python\t3\\.15\\.3\t.*\tsha256 \\+ github-attestations$'
expect_output 'accept the Rust stable channel' $'^rust\tstable\tstable\tdefault\t.*\tRustup distribution checksums$'
expect_output 'report a relayed digest' $'^zoxide\t.*\\(digest from mise-versions\\)$'
if [[ $(wc -l <"$scratch/stdout") == 12 ]]; then report ok 'list every tool installation'; else report fail 'list every tool installation' 'unexpected row count'; fi
expect_pass 'share one Python installation for coincident requests' coincident_case
expect_output 'bind both Python requests to the shared default' $'^python\t3\\.14\\.4\tlatest,3\\.14\tdefault\t'
expect_fail 'reject Python requests in the wrong order' 'configured requests' \
  rows_case '.config.tools.python = ["3.14", "latest"]'
expect_fail 'reject a Python 3.14 request bound to another minor' 'does not satisfy' \
  rows_case '.lock.tools.python[0].version = "3.15.1"'
expect_fail 'reject a latest Python older than 3.14' 'older version than the 3.14 request' \
  rows_case '.lock.tools.python[1].version = "3.13.9"'
expect_fail 'reject a Python request bound twice' 'the lockfile binds' \
  rows_case '.lock.tools.python[0].specifiers = ["3.14", "latest"]'
expect_fail 'reject Python without recorded attestations' 'attestations are not recorded' \
  rows_case 'del(.lock.tools.python[1]["platforms.linux-arm64"].provenance)'
expect_fail 'reject a numbered Rust toolchain for the stable request' 'does not satisfy stable' \
  rows_case '.lock.tools.rust[0].version = "1.100.1"'
expect_fail 'reject changed Rust components' 'rust: expected the default profile' \
  rows_case '.config.tools.rust.components = ["rust-src"]'
expect_fail 'reject a locally hashed artifact' 'no SHA-256 or SHA-512 digest' \
  rows_case '.lock.tools.bat[0]["platforms.linux-arm64"].checksum = "blake3:\("a" * 64)"'
expect_fail 'reject an artifact without a checksum' 'no SHA-256 or SHA-512 digest' \
  rows_case 'del(.lock.tools.btop[0]["platforms.linux-arm64"].checksum)'
expect_fail 'reject an artifact without a URL' 'no HTTPS artifact URL' \
  rows_case 'del(.lock.tools.delta[0]["platforms.linux-arm64"])'
expect_fail 'reject a plain HTTP artifact URL' 'no HTTPS artifact URL' \
  rows_case '.lock.tools.go[0]["platforms.linux-arm64"].url |= sub("^https"; "http")'
expect_fail 'reject an odd Node.js major for the LTS request' 'does not satisfy lts' \
  rows_case '.lock.tools.node[0].version = "25.9.0"'
expect_fail 'reject a tool missing from the lockfile' 'locked tools' \
  rows_case 'del(.lock.tools.lazydocker)'
expect_fail 'reject an extra configured tool' 'configured tools' \
  rows_case '.config.tools.jq = "latest"'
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

#
# Installed files, executables and default selections.
#
printf '# installed files and executables\n'
fs_home=$scratch/fs/home/developer
fs_installs=$fs_home/.local/share/mise/installs
rust_host=aarch64-unknown-linux-gnu
toolchain=$fs_home/.rustup/toolchains/stable-$rust_host
write_tool() {
  printf '#!/bin/sh\n%s\n' "$2" >"$1"
  chmod 0755 "$1"
}

# Recreate the fixture home so that no case sees another case's changes.
build_tool_tree() {
  rm -rf -- "$scratch/fs"
  mkdir -p "$fs_installs/bat/0.27.0/bin" "$fs_installs/btop/1.4.8/btop/bin" "$fs_installs/btop/1.4.8/btop/themes" \
    "$fs_installs/uv/0.13.17" "$fs_installs/python/3.15.3/bin" "$fs_installs/python/3.14.4/bin" "$fs_installs/rust" \
    "$fs_home/.cargo/bin" "$fs_home/.local/bin" "$toolchain/bin" "$scratch/fs/system"
  # shellcheck disable=SC2016 # The fixture scripts expand their own variables.
  write_tool "$fs_installs/bat/0.27.0/bin/bat" \
    'case $1 in --version) echo "bat ${FAKE_BAT_VERSION:-0.27.0} (979ba22)";; --list-*) echo Default;; esac'
  write_tool "$fs_installs/btop/1.4.8/btop/bin/btop" 'printf "btop version: \033[1m1.4.8\033[0m\nCompiled with: g++\n"'
  : >"$fs_installs/btop/1.4.8/btop/themes/default.theme"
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
    "$1"$'\t'"$2"$'\t'"$3"$'\t'"$4"$'\t'"$fs_installs/$1/$2"$'\t'sha256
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

expect_pass 'accept bat with its embedded assets' fresh tool_case bat 0.27.0 latest default
expect_pass 'accept btop with its distributed themes' fresh tool_case btop 1.4.8 latest default
expect_pass 'accept uv and uvx from one installation' fresh tool_case uv 0.13.17 latest default
expect_pass 'accept the default Python' fresh tool_case python 3.15.3 latest default
expect_pass 'accept the secondary Python by explicit version' fresh tool_case python 3.14.4 3.14 secondary
expect_pass 'accept the Rust stable toolchain through the Cargo link' fresh tool_case rust stable stable default
expect_fail 'reject a default that falls back to a system executable' 'the default bat is' fresh bat_fallback
expect_fail 'reject an executable that links outside its installation' 'not a user-owned executable' fresh bat_escape
expect_fail 'reject a version command that reports another version' 'reported' fresh bat_version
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
