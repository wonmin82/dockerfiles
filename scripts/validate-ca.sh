#!/usr/bin/env bash
# Shared by the host preflight and the image's CA registration layer.

is_ca_digest() {
  local LC_ALL=C
  [[ $1 =~ ^[0-9a-f]{64}$ ]]
}

ca_sha256() {
  local result
  # Read stdin so neither OpenSSL nor LibreSSL includes the file path in its output.
  result=$(LC_ALL=C openssl dgst -sha256 <"$1" 2>/dev/null) || return 1
  result=${result##* }
  is_ca_digest "$result" || return 1
  printf '%s\n' "$result"
}

split_ca_pem() {
  local bundle=$1 directory=$2 disallowed
  # Some awk implementations discard NUL bytes. Check the byte alphabet first.
  disallowed=$(LC_ALL=C tr -d '\011\012\015\040-\176' <"$bundle" | wc -c) ||
    die 'Cannot read the CA bundle.'
  [[ $disallowed =~ ^[[:blank:]]*0$ ]] || die 'CA input must be text in PEM certificate format.'
  LC_ALL=C CA_PEM_DIRECTORY="$directory" awk '
    function reject(message) {
      print message > "/dev/stderr"
      failed = 1
      exit 1
    }
    {
      sub(/\r$/, "")
      sub(/^[[:blank:]]+/, "")
      sub(/[[:blank:]]+$/, "")
    }
    /^$/ { next }
    /^-----BEGIN .*PRIVATE KEY-----$/ { reject("Private key blocks are forbidden in a CA bundle.") }
    $0 == "-----BEGIN CERTIFICATE-----" && !in_certificate {
      in_certificate = 1
      payload = ""
      next
    }
    $0 == "-----END CERTIFICATE-----" && in_certificate {
      if (payload !~ /^[A-Za-z0-9+\/]+=?=?$/ || length(payload) % 4 != 0)
        reject("Invalid or empty PEM certificate payload.")
      path = sprintf("%s/custom-ca-%03d.crt", ENVIRON["CA_PEM_DIRECTORY"], ++count)
      print "-----BEGIN CERTIFICATE-----" > path
      for (i = 1; i <= length(payload); i += 64) print substr(payload, i, 64) > path
      print "-----END CERTIFICATE-----" > path
      if (close(path) != 0) reject("Cannot write the normalized PEM certificate.")
      in_certificate = 0
      next
    }
    in_certificate && /^[A-Za-z0-9+\/=[:blank:]]+$/ {
      gsub(/[[:blank:]]/, "")
      payload = payload $0
      next
    }
    { reject("Unexpected data or malformed PEM block in the CA bundle.") }
    END {
      if (failed) exit 1
      if (in_certificate) reject("Incomplete PEM certificate block in the CA bundle.")
      if (!count) reject("The CA bundle must contain at least one PEM certificate.")
    }
  ' "$bundle" || die 'CA bundle parsing failed.'
}

validate_ca_bundle() {
  local bundle=$1 directory=$2 cert name details now reason
  split_ca_pem "$bundle" "$directory"
  now=$(LC_ALL=C date -u '+%Y%m%d%H%M%S') || die 'Cannot read the current UTC time.'
  [[ $now =~ ^[0-9]{14}$ ]] || die 'Cannot determine the current UTC time.'
  for cert in "$directory"/custom-ca-*.crt; do
    name=${cert##*/}
    LC_ALL=C openssl x509 -inform PEM -in "$cert" -outform PEM -out "$directory/normalized" 2>/dev/null ||
      die "$name is not a valid X.509 certificate."
    # Reject bytes that the decoder silently discarded, including data after the DER object.
    cmp -s "$cert" "$directory/normalized" || die "$name contains noncanonical or trailing data."
    details=$(LC_ALL=C openssl x509 -in "$cert" -noout -purpose -dates 2>/dev/null) ||
      die "Cannot inspect the CA properties and dates for $name."
    # Both libraries use check_ca for OCSP helper CA. Only a return value of 1,
    # printed as plain Yes, requires CA:TRUE and keyCertSign when Key Usage exists.
    [[ $'\n'$details$'\n' == *$'\nOCSP helper CA : Yes\n'* ]] ||
      die "$name requires Basic Constraints CA:TRUE and Certificate Sign if Key Usage is present."
    # Parse the libraries' default UTC date output without GNU/BSD date parsing.
    reason=$(LC_ALL=C awk -v now="$now" '
      BEGIN { split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", names); for (i in names) month[names[i]] = i }
      /^not(Before|After)=/ {
        key = substr($1, 1, index($1, "=") - 1)
        mon = substr($1, index($1, "=") + 1)
        if (NF != 5 || !(mon in month) || $2 !~ /^[0-9][0-9]?$/ ||
            $3 !~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ ||
            $4 !~ /^[0-9][0-9][0-9][0-9]$/ || $5 != "GMT" || ++seen[key] != 1) {
          bad = 1
          next
        }
        gsub(/:/, "", $3)
        time[key] = sprintf("%s%02d%02d%s", $4, month[mon], $2, $3) + 0
      }
      END {
        if (bad || !seen["notBefore"] || !seen["notAfter"] || time["notBefore"] > time["notAfter"])
          print "has invalid validity dates"
        else if (now < time["notBefore"]) print "is not yet valid"
        else if (now > time["notAfter"]) print "has expired"
      }
    ' <<<"$details") || die "Cannot check the validity dates for $name."
    [[ -z $reason ]] || die "$name $reason."
  done
}
