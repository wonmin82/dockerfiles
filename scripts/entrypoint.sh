#!/usr/bin/env bash
set -euo pipefail

die() {
  printf 'entrypoint: %s\n' "$*" >&2
  exit 1
}

install -d -o root -g root -m 0755 /run/sshd
account=$(getent passwd developer) || die 'The developer account is missing.'
[[ $account == *:/home/developer:/bin/zsh && -d /home/developer ]] ||
  die 'The developer account must have /home/developer and /bin/zsh.'

directory=/etc/ssh/authorized_keys
key=$directory/developer
[[ -d $directory && ! -L $directory && -f $key && ! -L $key ]] ||
  die "Missing or unsafe authorized key at $key. Create the container with a public key."
# shellcheck source=scripts/public-key.sh
source /usr/local/lib/dockerfiles/public-key.sh
if ! public_key_fields "$key" >/dev/null || ! ssh-keygen -l -f "$key" >/dev/null; then
  die "Invalid SSH public key at $key."
fi
chown root:root "$directory" "$key"
chmod 0755 "$directory"
chmod 0644 "$key"

ssh-keygen -A || die 'Host key generation failed.'
/usr/sbin/sshd -t || die 'The SSH server configuration is invalid.'
exec /usr/sbin/sshd -D -e
