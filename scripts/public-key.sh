#!/usr/bin/env bash

# Accept one OpenSSH public key and output only its type and base64 blob.
public_key_fields() {
  LC_ALL=C awk '
    NR == 1 && $1 ~ /^(ssh-(ed25519|rsa)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh[.]com)$/ &&
      $2 ~ /^[A-Za-z0-9+\/]+=?=?$/ { print $1, $2; valid = 1 }
    END { exit !(valid && NR == 1) }
  ' <"$1"
}
