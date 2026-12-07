#!/usr/bin/env bash
set -euo pipefail

die() {
  printf 'entrypoint: %s\n' "$*" >&2
  exit 1
}

# The image build fills in these literals. Container environment variables cannot change them.
readonly username='@DEV_USER@' uid='@DEV_UID@' gid='@DEV_GID@'
readonly home=/home/$username
account=$(getent passwd "$username") || die "The development account '$username' is missing."
group=$(getent group "$gid") || die "The development group for GID $gid is missing."
IFS=: read -r actual_user _ actual_uid actual_gid _ actual_home actual_shell <<<"$account"
[[ $account != *$'\n'* && $group != *$'\n'* && $actual_user == "$username" &&
  $actual_uid == "$uid" && $actual_gid == "$gid" && ${group%%:*} == "$username" &&
  $actual_home == "$home" && $actual_shell == /bin/zsh &&
  -d $home && ! -L $home ]] ||
  die "The account '$username' must match the image identity ($uid:$gid, $home, /bin/zsh)."

install -d -o root -g root -m 0755 /run/sshd
directory=/etc/ssh/authorized_keys
key=$directory/$username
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
