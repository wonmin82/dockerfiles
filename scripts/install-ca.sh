#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

die() {
  printf 'install-ca: %s\n' "$*" >&2
  exit 1
}

request=${1:?Missing CUSTOM_CA_SHA256}
secret=/run/secrets/custom_ca
if [[ $request == none ]]; then
  [[ ! -e $secret && ! -L $secret ]] || die 'custom_ca secret supplied with CUSTOM_CA_SHA256=none.'
  exit 0
fi

# shellcheck source=scripts/validate-ca.sh
source /tmp/validate-ca.sh
is_ca_digest "$request" || die 'CUSTOM_CA_SHA256 must be none or 64 lowercase hexadecimal digits.'
[[ -f $secret && -r $secret ]] || die 'Requested custom_ca secret is missing or unreadable.'
actual=$(ca_sha256 "$secret") || die 'Cannot calculate the custom_ca secret digest.'
[[ $actual == "$request" ]] || die 'The custom_ca secret does not match CUSTOM_CA_SHA256.'

umask 077
scratch=$(mktemp -d /tmp/dockerfiles-ca.XXXXXXXXXX) || die 'Cannot create private CA scratch directory.'
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
validate_ca_bundle "$secret" "$scratch"

directory=/usr/local/share/ca-certificates/dockerfiles
bundle=/etc/ssl/certs/ca-certificates.crt
install -d -o root -g root -m 0755 -- "$directory"
[[ ! -L $directory && $(stat -c '%u:%g:%a' -- "$directory") == 0:0:755 ]] ||
  die 'Unexpected ownership or permissions for the custom CA directory.'
for cert in "$scratch"/custom-ca-*.crt; do
  destination=$directory/${cert##*/}
  install -o root -g root -m 0644 -- "$cert" "$destination"
  [[ -f $destination && ! -L $destination && $(stat -c '%u:%g:%a' -- "$destination") == 0:0:644 ]] ||
    die 'Unexpected ownership or permissions for an installed custom CA.'
done

# Keep the normal image umask when generating the shared CA bundle and links.
(
  umask 022
  update-ca-certificates
) || die 'System CA registration failed.'
[[ -f $bundle && -r $bundle && -s $bundle ]] || die 'The integrated system CA bundle is missing or unreadable.'

mkdir -- "$scratch/system"
split_ca_pem "$bundle" "$scratch/system"
for cert in "$scratch"/system/custom-ca-*.crt; do
  openssl x509 -in "$cert" -noout -sha256 -fingerprint 2>/dev/null ||
    die 'Cannot fingerprint a certificate in the integrated system CA bundle.'
done >"$scratch/system-fingerprints"
for cert in "$directory"/custom-ca-*.crt; do
  fingerprint=$(openssl x509 -in "$cert" -noout -sha256 -fingerprint 2>/dev/null) ||
    die 'Cannot fingerprint an installed custom CA.'
  grep -Fxq -- "$fingerprint" "$scratch/system-fingerprints" ||
    die "Installed CA ${cert##*/} is missing from the integrated system CA bundle."
done

install -d -o root -g root -m 0755 /etc/dockerfiles
printf '%s\n' "SSL_CERT_FILE=$bundle" "REQUESTS_CA_BUNDLE=$bundle" "NODE_EXTRA_CA_CERTS=$bundle" \
  >"$scratch/custom-ca.env"
install -o root -g root -m 0644 -- "$scratch/custom-ca.env" /etc/dockerfiles/custom-ca.env
