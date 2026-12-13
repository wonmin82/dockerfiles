#!/usr/bin/env bash
set -euo pipefail

readonly colima_profile=dockerfiles
readonly colima_context=colima-$colima_profile
readonly colima_default_disk=40
readonly gib=1073741824

usage() {
  cat <<'HELP'
Usage: docker-env.sh <target> <command> [options]

Targets:
  colima    Inspect configuration or manage the dedicated VM on macOS
  docker    Manage development images and containers

Examples:
  docker-env.sh colima start
  docker-env.sh docker build
  docker-env.sh docker create
  docker-env.sh docker start
  docker-env.sh docker ssh

Run '<target> --help' for more information.
HELP
}

config_options_usage() {
  cat <<'HELP'

  --config PATH        Read this file in place of the repository's docker-env.conf
  --no-config         Use CLI options and defaults without reading a file
HELP
}

colima_usage() {
  if [[ -z ${1:-} ]]; then
    cat <<'HELP'
Usage: docker-env.sh colima <command> [options]

Commands:
  start     Create or start the dedicated VM
  stop      Stop the VM
  restart   Restart an existing VM
  status    Show configured requests, VM state and runtime disk state
  config    Show resolved start settings without querying Colima
  remove    Delete the stopped VM, optionally including its Docker data
  help      Show this help
HELP
    printf '\nProfile: %s. Docker context: %s. VM management requires macOS.\n' "$colima_profile" "$colima_context"
    config_options_usage
    return
  fi
  case $1 in
    start | config)
      printf 'Usage: docker-env.sh colima %s [options]\n\n' "$1"
      printf '  --disk SIZE     Exact Docker data disk GiB, overrides colima.disk_min\n'
      printf '                  Default for a new disk: %s GiB\n' "$colima_default_disk"
      printf '  --cpus COUNT    Number of vCPUs (native default when unset)\n'
      printf '  --memory SIZE   Memory in GiB (native default when unset)\n'
      printf '\nChange resources with an explicit stop and start. Disk changes only expand the disk.\n'
      ;;
    remove)
      printf 'Usage: docker-env.sh colima remove [options]\n\n'
      printf '  --data   Also remove Docker data. Colima prompts for confirmation.\n'
      ;;
    *)
      printf 'Usage: docker-env.sh colima %s [options]\n\n' "$1"
      printf 'Profile: %s\n' "$colima_profile"
      ;;
  esac
  config_options_usage
}

docker_usage() {
  if [[ -n ${1:-} ]]; then
    printf 'Usage: docker-env.sh docker %s [options]\n' "$1"
  else
    cat <<'HELP'
Usage: docker-env.sh docker <command> [options]

Commands:
  build         Build or update the managed image tag
  create        Create a stopped container and copy in one SSH public key
  start         Start the container
  stop          Stop the container
  restart       Restart the container or start it if stopped
  ssh           Open an SSH session
  shell         Open a Zsh login shell with Docker exec
  status        Show resolved settings, image and container state
  config        Show resolved settings without querying Docker
  remove        Remove the stopped container and its container-local data
  remove-image  Remove the managed image tag when unused
  help          Show this help
HELP
  fi
  printf '\nOptions after the command:\n'
  printf '  --context NAME      Docker context (macOS default: %s, Linux: existing Docker settings)\n' "$colima_context"
  cat <<'HELP'
  --ubuntu VERSION    26.04 (default) or 24.04
  --platform PLATFORM linux/arm64 or linux/amd64 (default: Engine native)
  --user USERNAME     Development account and group (default: developer)
  --uid UID           Developer UID (default: 1000)
  --gid GID           Developer GID (default: 1000)
HELP
  config_options_usage
  case ${1:-} in
    '') printf '\nRun a command with --help to see its specific options.\n' ;;
    build)
      cat <<'HELP'

  --pull               Check for a newer base image
  --no-cache           Rebuild image layers
HELP
      ;;
    create | config)
      cat <<'HELP'

  --workspace PATH     Bind an existing directory to /workspace (default: none)
  --ssh-port PORT      Published SSH port (defaults below)
  --ssh-bind ADDRESS   Published SSH bind address (default: 127.0.0.1)
  --ssh-public-key PATH
                       OpenSSH public key (default: first existing id_ed25519.pub,
                       id_ecdsa.pub, or id_rsa.pub in ~/.ssh)

Default SSH ports: 26.04 arm64 11022, 26.04 amd64 12022,
                   24.04 arm64 13022, 24.04 amd64 14022
HELP
      ;;
  esac
  case ${1:-} in
    ssh | config)
      cat <<'HELP'

  --identity-file PATH  Restrict authentication to the supplied identity (default: OpenSSH selection)
HELP
      ;;
  esac
  case ${1:-} in
    build | config)
      cat <<'HELP'

  --ca-cert PATH       Select a custom PEM CA certificate or bundle
  --no-ca-cert         Ignore the configured custom CA for this request
HELP
      ;;
  esac
  if [[ ${1:-} == ssh ]]; then
    cat <<'HELP'
  --forward-agent       Forward the local SSH agent (default: off)
HELP
  fi
}

die() {
  printf 'docker-env: %s\n' "$*" >&2
  exit 1
}

need_value() {
  (($# >= 2)) && [[ -n $2 && $2 != -* ]] || die "$1 requires a value."
}

remember_option() {
  [[ $seen_options != *" $1 "* ]] || die "Duplicate option: $1"
  seen_options+="$1 "
}

valid_id() {
  [[ $1 =~ ^[1-9][0-9]{0,9}$ ]] && (($1 <= 4294967294))
}

valid_port() {
  [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (($1 <= 65535))
}

valid_ipv4() {
  local address=$1 part
  local -a parts
  [[ $address =~ ^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$ ]] || return 1
  IFS=. read -r -a parts <<<"$address"
  for part in "${parts[@]}"; do
    ((10#$part <= 255)) || return 1
  done
}

valid_bind() {
  local address=$1 groups separators
  if [[ $address != *:* ]]; then
    valid_ipv4 "$address"
    return
  fi
  if [[ $address == *.* ]]; then
    valid_ipv4 "${address##*:}" || return 1
    address=${address%:*}:0:0
  fi
  local hextets='[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{1,4})*'
  if [[ $address == *::* ]]; then
    [[ $address =~ ^($hextets)?::($hextets)?$ ]] || return 1
    groups=${address/::/:}
    groups=${groups#:}
    groups=${groups%:}
    separators=${groups//[^:]/}
    (("${#separators}" < 7))
  else
    [[ $address =~ ^[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{1,4}){7}$ ]]
  fi
}

derive_docker_target() {
  arch=${platform#linux/}
  if [[ -z $ssh_port ]]; then
    case $ubuntu-$arch in
      26.04-arm64) ssh_port=11022 ;;
      26.04-amd64) ssh_port=12022 ;;
      24.04-arm64) ssh_port=13022 ;;
      24.04-amd64) ssh_port=14022 ;;
    esac
  fi
  local suffix=$ubuntu-$arch$identity_suffix
  image_tag=docker-ubuntu:$suffix
  container_name=docker-ubuntu-$suffix
}

get_image() {
  local ids record actual_platform managed actual_ubuntu actual_arch actual_uid actual_gid revision actual_user
  image_id=
  ids=$("${docker[@]}" image ls --no-trunc --quiet --filter "reference=$image_tag")
  [[ -n $ids ]] || return 0
  [[ $ids =~ ^sha256:[0-9a-f]{64}$ ]] || die "Unexpected image listing for $image_tag."
  record=$("${docker[@]}" image inspect --format "{{.Id}}|{{.Os}}/{{.Architecture}}|$label_fields" "$image_tag")
  IFS='|' read -r image_id actual_platform managed actual_ubuntu actual_arch actual_uid actual_gid revision actual_user <<<"$record"
  [[ $record != *$'\n'* && $ids == "$image_id" && $actual_platform == "$platform" &&
    $managed == true && $actual_ubuntu == "$ubuntu" && $actual_arch == "$arch" &&
    $actual_uid == "$uid" && $actual_gid == "$gid" && $revision =~ ^[0-9a-f]{40}$ ]] ||
    die "Refusing image tag $image_tag with mismatched identity or ownership."
  [[ -n $actual_user ]] ||
    die "Image $image_tag lacks the development user label. Back up its containers and migrate the legacy tag before rebuilding. See README.md."
  [[ $actual_user == "$username" ]] ||
    die "Image $image_tag has a development user label that does not match '$username'."
}

get_container() {
  local ids record name hostname managed actual_ubuntu actual_arch actual_uid actual_gid revision actual_user
  local name_pattern=${container_name//./[.]}
  container_id=
  container_image=
  container_state=
  ids=$("${docker[@]}" container ls --all --no-trunc --quiet --filter "name=^/$name_pattern$")
  [[ -n $ids ]] || return 0
  [[ $ids =~ ^[0-9a-f]{64}$ ]] || die "Unexpected container listing for $container_name."
  record=$("${docker[@]}" container inspect \
    --format "{{.Name}}|{{.Config.Hostname}}|{{.Image}}|{{.State.Status}}|$label_fields" "$ids")
  IFS='|' read -r name hostname container_image container_state managed actual_ubuntu actual_arch actual_uid actual_gid revision actual_user <<<"$record"
  [[ $record != *$'\n'* && $name == "/$container_name" && $hostname == "$container_name" &&
    $container_image =~ ^sha256:[0-9a-f]{64}$ && -n $container_state &&
    $managed == true && $actual_ubuntu == "$ubuntu" && $actual_arch == "$arch" &&
    $actual_uid == "$uid" && $actual_gid == "$gid" && $revision =~ ^[0-9a-f]{40}$ ]] ||
    die "Refusing container $container_name with mismatched identity or ownership."
  [[ -n $actual_user ]] ||
    die "Container $container_name lacks the development user label. Back up its data and recreate it from a rebuilt image. See README.md."
  [[ $actual_user == "$username" ]] ||
    die "Container $container_name has a development user label that does not match '$username'."
  container_id=$ids
}

require_container() {
  get_container
  [[ -n $container_id ]] || die "Container $container_name does not exist. Run create first."
}

require_running() {
  require_container
  [[ $container_state == running ]] || die "Container $container_name is $container_state. Run start first."
  local account actual_user actual_uid actual_gid actual_home actual_shell
  account=$("${docker[@]}" container exec --user "$username:$username" "$container_id" /usr/bin/getent passwd "$username") ||
    die "Cannot verify account '$username' in $container_name."
  IFS=: read -r actual_user _ actual_uid actual_gid _ actual_home actual_shell <<<"$account"
  [[ $account != *$'\n'* && $actual_user == "$username" && $actual_uid == "$uid" &&
    $actual_gid == "$gid" && $actual_home == "$dev_home" && $actual_shell == /bin/zsh ]] ||
    die "Account '$username' in $container_name does not match the selected environment."
}

prepare_ca_build() {
  local tool
  if [[ ! -e $ca_cert && ! -L $ca_cert ]]; then
    die 'The selected CA file is missing or cannot be accessed.'
  fi
  [[ -f $ca_cert ]] || die 'The selected CA file must be a regular file or a symlink to one.'
  [[ -r $ca_cert ]] || die 'The selected CA file is unreadable.'
  for tool in openssl mktemp cat tr wc awk date cmp rm; do
    command -v "$tool" >/dev/null || die "Custom CA validation requires $tool on the host."
  done

  # Use a fixed absolute template so the secret source is a single CSV field
  # even when the user's CA path or TMPDIR contains commas, quotes or spaces.
  trap 'if [[ -n $ca_temp ]]; then rm -rf -- "$ca_temp" || die "Cannot remove the private CA snapshot."; fi' EXIT
  trap 'interrupt_ca_build 130' INT
  trap 'interrupt_ca_build 143' TERM
  ca_temp=$(
    umask 077
    mktemp -d /tmp/dockerfiles-ca.XXXXXXXXXX
  ) || die 'Cannot create a private CA snapshot directory.'
  ca_snapshot=$ca_temp/bundle.pem
  if ! (
    umask 077
    cat <"$ca_cert" >"$ca_snapshot"
  ) 2>/dev/null; then
    die 'Cannot copy the selected CA file to a private snapshot.'
  fi
  [[ -s $ca_snapshot ]] || die 'The selected CA file is empty.'
  # shellcheck source=scripts/validate-ca.sh
  source "$repo_dir/scripts/validate-ca.sh"
  validate_ca_bundle "$ca_snapshot" "$ca_temp"
  ca_digest=$(ca_sha256 "$ca_snapshot") || die 'Cannot calculate the CA snapshot SHA-256.'
}

interrupt_ca_build() {
  if [[ -n $ca_build_pid ]]; then
    kill -TERM "$ca_build_pid" 2>/dev/null || true
    wait "$ca_build_pid" || true
  fi
  exit "$1"
}

build_image() {
  get_image
  local remote=https://github.com/wonmin82/dotfiles.git line revision
  local ref=$'\trefs/heads/main'
  line=$(GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code "$remote" refs/heads/main) ||
    die 'Unable to resolve the latest dotfiles main revision.'
  revision=${line%"$ref"}
  [[ $revision =~ ^[0-9a-f]{40}$ && $line == "$revision$ref" ]] ||
    die 'Dotfiles main did not resolve to exactly one valid revision.'

  # docker build normally selects the Engine's bundled builder. Drop the environment override.
  unset BUILDX_BUILDER
  export DOCKER_BUILDKIT=1
  if [[ -n $ca_snapshot ]]; then
    build+=(--secret "id=custom_ca,src=$ca_snapshot" --build-arg "CUSTOM_CA_SHA256=$ca_digest")
  fi
  build+=(--platform "$platform" --tag "$image_tag"
    --build-arg "UBUNTU_VERSION=$ubuntu" --build-arg "DEV_USER=$username" --build-arg "DEV_UID=$uid"
    --build-arg "DEV_GID=$gid" --build-arg "DOTFILES_REVISION=$revision" "$repo_dir")
  if [[ -n $ca_snapshot ]]; then
    # A trapped signal interrupts Bash's wait, allowing it to stop the build
    # and remove the snapshot even when the signal was sent only to this CLI.
    "${build[@]}" &
    ca_build_pid=$!
    wait "$ca_build_pid"
    ca_build_pid=
  else
    "${build[@]}"
  fi
}

physical_directory() {
  # Preserve trailing newlines so the caller can reject them instead of mounting a different path.
  (CDPATH='' cd -P -- "$1" && pwd -P && printf '.')
}

workspace_path() {
  local path home storage ancestor
  [[ -d $workspace ]] || die "Workspace is not an existing directory: $(printf '%q' "$workspace")"
  path=$(physical_directory "$workspace" 2>/dev/null) || die "Cannot resolve workspace: $(printf '%q' "$workspace")"
  home=$(physical_directory "${HOME:?HOME is required to validate a workspace}") ||
    die 'Cannot resolve HOME to validate the workspace.'
  path=${path%$'\n.'}
  home=${home%$'\n.'}
  [[ $path != / && $path != "$home" ]] || die 'The host root and entire HOME cannot be mounted.'
  if [[ $host_os == Darwin && $context == "$colima_context" ]]; then
    storage=$(physical_directory "$colima_home") || die 'Cannot resolve the Colima configuration home to validate the workspace.'
    storage=${storage%$'\n.'}
    [[ $storage != / ]] || die 'The resolved Colima configuration home is the filesystem root.'
    # Compare directory identity so a spelling difference on macOS cannot bypass the check.
    ancestor=$path
    while [[ -n $ancestor ]]; do
      [[ ! $ancestor -ef $storage ]] ||
        die 'The workspace is inside Colima-managed storage. Choose a directory outside the Colima configuration and VM data directories.'
      ancestor=${ancestor%/*}
    done
  fi
  # --mount uses CSV parsing, including on Docker Desktop and Colima.
  [[ $path != *[[:cntrl:]]* && $path != *','* && $path != *'"'* ]] ||
    die 'Workspace paths cannot contain control characters, commas, or quotes.'
  printf '%s\n' "$path"
}

choose_key() {
  local candidate
  if [[ -n $public_key ]]; then
    return
  fi
  for candidate in "${HOME:?HOME is required to find a public key}"/.ssh/id_{ed25519,ecdsa,rsa}.pub; do
    if [[ -e $candidate || -L $candidate ]]; then
      public_key=$candidate
      return
    fi
  done
  die 'No login public key was found. Provide an OpenSSH .pub file with --ssh-public-key.'
}

create_container() (
  get_container
  [[ -z $container_id ]] || die "Container $container_name already exists."
  get_image
  [[ -n $image_id ]] || die "Image $image_tag does not exist. Run build first."

  local bind=$ssh_bind path raw_id temp created=''
  local -a command=("${docker[@]}" container create --init --restart unless-stopped
    --name "$container_name" --hostname "$container_name")
  if [[ $bind == *:* ]]; then
    bind="[$bind]"
  fi
  command+=(--publish "$bind:$ssh_port:22/tcp")
  if [[ -n $workspace ]]; then
    path=$(workspace_path)
    command+=(--mount "type=bind,source=$path,target=/workspace")
  fi

  choose_key
  [[ -f $public_key && -r $public_key ]] || die "Cannot read public key file: $(printf '%q' "$public_key")"
  # shellcheck source=scripts/public-key.sh
  source "$repo_dir/scripts/public-key.sh"
  temp=$(mktemp -d "${TMPDIR:-/tmp}/docker-env.XXXXXXXX")
  # shellcheck disable=SC2329 # Invoked by the subshell's EXIT trap.
  cleanup_create() {
    local result=$?
    if [[ -n $created ]]; then
      if ! "${docker[@]}" container rm "$created" >/dev/null; then
        printf 'docker-env: Rollback failed for newly created container %s. Inspect it before retrying.\n' "$created" >&2
        result=1
      fi
    fi
    rm -rf -- "$temp"
    exit "$result"
  }
  trap cleanup_create EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if ! public_key_fields "$public_key" >"$temp/key" || ! ssh-keygen -l -f "$temp/key" >/dev/null 2>&1; then
    die "Expected a single supported OpenSSH public key: $(printf '%q' "$public_key")"
  fi
  chmod 0644 "$temp/key"

  local mapped_loopback='^[0:]*:[fF]{4}:(127\.[0-9.]+|7[fF][0-9a-fA-F]{2}:[0-9a-fA-F]{1,4})$'
  if [[ $ssh_bind != 127.* && ! $ssh_bind =~ ^[0:]*:0*1$ && ! $ssh_bind =~ $mapped_loopback ]]; then
    printf 'docker-env: Warning: SSH published at %s:%s may be accessible from other hosts.\n' "$bind" "$ssh_port" >&2
  fi
  raw_id=$("${command[@]}" "$image_id")
  [[ $raw_id =~ ^[0-9a-f]{64}$ ]] || die 'Docker create did not return a full container ID.'
  created=$raw_id
  "${docker[@]}" cp "$temp/key" "$created:/etc/ssh/authorized_keys/$username" ||
    die "Cannot copy the public key into $container_name."
  created=
  printf 'Created %s (%s). Run start to launch sshd.\n' "$container_name" "$raw_id"
)

connect_ssh() {
  require_running
  local mappings host port extra target='' target_port=''
  mappings=$("${docker[@]}" container inspect \
    --format '{{range index .NetworkSettings.Ports "22/tcp"}}{{println .HostIp .HostPort}}{{end}}' "$container_id")
  while read -r host port extra; do
    [[ -n $host ]] || continue
    if [[ -n $extra ]] || ! valid_bind "$host" || ! valid_port "$port"; then
      die "Unexpected SSH port mapping for $container_name."
    fi
    case $host in
      0.0.0.0) host=127.0.0.1 ;;
      ::) host=::1 ;;
    esac
    if [[ -z $target || $host == 127.0.0.1 ]]; then
      target=$host
      target_port=$port
    fi
  done <<<"$mappings"
  [[ -n $target ]] || die "No published TCP port for SSH on $container_name."

  local -a command=(ssh -F /dev/null -S none "$agent" -o StrictHostKeyChecking=ask
    -o UpdateHostKeys=no -o PreferredAuthentications=publickey -p "$target_port" -l "$username")
  if [[ -n $identity ]]; then
    [[ -f $identity && -r $identity ]] || die "Cannot read SSH identity file: $(printf '%q' "$identity")"
    command+=(-i "$identity" -o IdentitiesOnly=yes)
  fi
  exec "${command[@]}" -- "$target"
}

show_docker_connection() {
  local LC_ALL=C
  local selected=$context host=$endpoint
  if [[ -z $selected ]]; then
    selected=$("${docker[@]}" context show) || die 'Cannot identify the current Docker connection.'
  fi
  if [[ -z $host ]]; then
    host=$("${docker[@]}" context inspect --format '{{.Endpoints.docker.Host}}' -- "$selected") ||
      die 'Cannot inspect the selected Docker connection.'
  fi
  # Context endpoints may contain credentials or other sensitive URL components.
  case $host in
    *'@'* | *'?'* | *'#'*) host='redacted endpoint' ;;
  esac
  printf 'Selected Docker connection: %q (%q)\n' "$selected" "$host"
}

container_workspace_mount() {
  "${docker[@]}" container inspect \
    --format '{{range .Mounts}}{{if and (eq .Type "bind") (eq .Destination "/workspace")}}{{printf "%q" .Source}}{{end}}{{end}}' \
    "$container_id"
}

show_ca_metadata() {
  local record value
  # JSON-quote values to keep newlines and other malformed values out of status.
  # A missing map entry and a deliberately empty label are distinct.
  record=$("${docker[@]}" "$1" inspect --format \
    "{{range \$key, \$value := .Config.Labels}}{{if eq \$key \"$label.ca-sha256\"}}{{json \$value}}{{end}}{{end}}" "$2")
  case $record in
    '') value='unknown (legacy metadata)' ;;
    '"none"') value='no custom CA selected' ;;
    *)
      local digest_pattern='^"([0-9a-f]{64})"$' LC_ALL=C
      if [[ $record =~ $digest_pattern ]]; then
        value="custom CA configured (SHA-256 ${BASH_REMATCH[1]})"
      else
        value='invalid metadata'
      fi
      ;;
  esac
  printf '  Custom CA at build time: %s\n' "$value"
}

show_status() {
  get_image
  get_container
  show_docker_config
  show_docker_connection
  printf 'Image %s: %s\n' "$image_tag" "${image_id:-absent}"
  if [[ -n $image_id ]]; then show_ca_metadata image "$image_id"; fi
  printf 'Container %s: %s\n' "$container_name" "${container_state:-absent}"
  if [[ -n $container_id ]]; then
    local mount ports
    show_ca_metadata container "$container_id"
    mount=$(container_workspace_mount)
    ports=$("${docker[@]}" container inspect \
      --format '  Created SSH bindings: {{json (index .HostConfig.PortBindings "22/tcp")}}
  Live SSH port mappings: {{json (index .NetworkSettings.Ports "22/tcp")}}' "$container_id")
    printf '  ID: %s\n  Image in use: %s\n' "$container_id" "$container_image"
    printf '  Actual workspace bind: %s\n%s\n' "${mount:-none}" "$ports"
    if [[ -n $image_id && $image_id != "$container_image" ]]; then
      printf '  Recreate the container to use the current image tag.\n'
    fi
  fi
}

remove_container() {
  get_container
  [[ -n $container_id ]] || {
    printf 'Container %s is absent.\n' "$container_name"; return
  }
  case $container_state in
    created | exited | dead) ;;
    *) die "Container $container_name is $container_state. Stop it before removal." ;;
  esac

  local mounts
  mounts=$(container_workspace_mount)
  show_docker_config >&2
  show_docker_connection >&2
  printf 'Removal target: container %s (%s), state %q\nActual workspace bind: %s\n' \
    "$container_name" "$container_id" "$container_state" "${mounts:-none}" >&2
  printf 'Removing %s deletes its writable layer, including %s and any local source, Git repos, history, Atuin data, settings, packages, and runtimes.\n' \
    "$container_name" "$dev_home" >&2
  if [[ -n $mounts ]]; then
    printf 'Files in the host workspace %s mounted at /workspace are preserved.\n' "$mounts" >&2
  fi
  "${docker[@]}" container rm "$container_id"
}

remove_image() {
  local references verified_image
  get_image
  [[ -n $image_id ]] || {
    printf 'Image %s is absent.\n' "$image_tag"; return
  }
  verified_image=$image_id
  references=$("${docker[@]}" container ls --all --quiet --filter "ancestor=$verified_image")
  [[ -z $references ]] || die "A container references $image_tag or an image derived from it."
  show_docker_config >&2
  show_docker_connection >&2
  printf 'Removal target: image %s (%s), no container references or mounts\n' "$image_tag" "$verified_image" >&2
  printf 'Removing the tag can remove unreferenced image layers. Host files and Docker volumes are preserved.\n' >&2
  get_image
  [[ $image_id == "$verified_image" ]] || die "Image tag $image_tag changed during removal."
  "${docker[@]}" image rm --no-prune "$image_tag"
}

colima_paths() {
  local default_home="${HOME:?HOME is required for Colima}/.colima"
  # Follow Colima's config-home precedence without creating any directories here.
  if [[ -n ${COLIMA_HOME:-} && -e $COLIMA_HOME ]]; then
    colima_home=$COLIMA_HOME
  elif [[ -e $default_home || ! ${XDG_CONFIG_HOME+x} ]]; then
    colima_home=$default_home
  else
    colima_home=$XDG_CONFIG_HOME/colima
  fi
  colima_home=${colima_home%/}
  [[ $colima_home == /* && $colima_home != *[[:cntrl:]]* ]] ||
    die 'The Colima configuration home must be an absolute path.'
  if [[ -e $colima_home && ! -d $colima_home ]]; then
    die 'The Colima configuration home is not a directory.'
  fi
  colima_profile_dir=$colima_home/$colima_profile
  colima_socket=$colima_profile_dir/docker.sock
  [[ ! -L $colima_profile_dir && ! -L $colima_socket ]] ||
    die "Refusing a symbolic link at the dedicated Colima profile or socket: $colima_socket"
}

colima_context_endpoint() {
  docker context inspect "$colima_context" --format '{{.Endpoints.docker.Host}}'
}

colima_context_matches() {
  local endpoint
  endpoint=$(colima_context_endpoint) || return 1
  if [[ $endpoint != "unix://$colima_socket" ]]; then
    printf "docker-env: Docker context '%s' does not point to the dedicated socket %s.\n" "$colima_context" "$colima_socket" >&2
    return 1
  fi
}

verify_colima_context() {
  local contexts
  contexts=$(docker context ls --format '{{.Name}}') || die 'Cannot read Docker contexts.'
  if [[ $'\n'$contexts$'\n' == *$'\n'"$colima_context"$'\n'* ]]; then
    colima_context_matches || die "Cannot verify Docker context '$colima_context'."
  fi
}

protect_active_colima_context() {
  local active
  active=$(docker context show) || die 'Cannot verify the active Docker context.'
  [[ $active != "$colima_context" && $environment_context != "$colima_context" ]] ||
    die "Docker context '$colima_context' is active. Select another context yourself before stopping or deleting the VM."
}

# Colima and Lima emit one JSON object per record, even with a single profile.
colima_record() {
  jq -cs --arg name "$1" '
    if all(.[]; type == "object" and (.name | type == "string")) then
      map(select(.name == $name))
      | if length > 1 then error("duplicate record") else .[0] // empty end
    else error("invalid record shape") end
  '
}

colima_recovery() {
  printf 'docker-env: %s\nColima profile: %s\nVM state: %s\nRuntime disk bytes: %s\n' \
    "$1" "$colima_profile" "$vm_state" "${disk_bytes:-absent}" >&2
  printf 'Inspect with: env -u COLIMA_PROFILE colima list --json\n              LIMA_HOME=%q limactl disk list --json %q\n' \
    "$LIMA_HOME" "$colima_context" >&2
  if [[ -n $vm_record ]]; then
    jq -r --argjson gib "$gib" '
      "VM allocation: \(.cpus // "unknown") vCPUs, \(.memory | if type == "number" and . > 0 then "\(. / $gib) GiB" else "unknown memory" end)"
    ' <<<"$vm_record" >&2
  fi
  printf 'Back up any existing data before cleanup. See the recovery steps in README.md, then run docker-env.sh colima status.\n' >&2
  exit 1
}

read_colima_vm() {
  local records
  vm_state=Unknown
  vm_record=
  # Targeted Lima listings used by Colima can fail for an absent profile.
  # Use the unfiltered JSON list and only consult the path if the record is missing.
  if [[ -d $LIMA_HOME ]]; then
    records=$(colima list --json) || colima_recovery 'Cannot list Colima profiles.'
    vm_record=$(colima_record "$colima_profile" <<<"$records") || colima_recovery 'Cannot parse Colima profile state.'
  fi
  if [[ -n $vm_record ]]; then
    vm_state=$(jq -er '.status | strings | select(length > 0)' <<<"$vm_record") ||
      colima_recovery 'Cannot determine the VM state.'
  else
    [[ ! -e $colima_vm_dir && ! -L $colima_vm_dir ]] ||
      colima_recovery 'Lima has an instance path without a readable Colima record. VM initialization may be incomplete.'
    vm_state=Absent
  fi
}

read_colima_disk() {
  local records disk_record state_path
  disk_bytes=unknown
  disk_attachment=
  disk_record=
  for state_path in "$LIMA_HOME/_disks" "$colima_disk_dir" "$colima_disk_dir/datadisk"; do
    [[ ! -L $state_path ]] || colima_recovery "Refusing a symbolic link in the dedicated Colima disk state: $state_path"
  done
  if [[ -e $LIMA_HOME/_disks && (! -d $LIMA_HOME/_disks || ! -r $LIMA_HOME/_disks || ! -x $LIMA_HOME/_disks) ]]; then
    colima_recovery 'Cannot inspect the Lima disk directory.'
  fi
  if [[ -d $LIMA_HOME ]]; then
    records=$(limactl disk list --json) || colima_recovery 'Cannot list Lima runtime disks.'
    disk_record=$(colima_record "$colima_context" <<<"$records") || colima_recovery 'Cannot parse Lima disk state.'
  fi
  if [[ -z $disk_record ]]; then
    # Lima can log an unreadable disk and omit it from a successful list operation.
    [[ ! -e $colima_disk_dir && ! -L $colima_disk_dir ]] ||
      colima_recovery 'A runtime disk path exists without a readable Lima record. Disk initialization may be incomplete.'
    disk_bytes=
    return 0
  fi
  disk_attachment=$(jq -er '.instance | strings' <<<"$disk_record") || colima_recovery 'Cannot determine which VM uses the runtime disk.'
  [[ -z $disk_attachment || ($disk_attachment == "$colima_context" && $vm_state != Absent) ]] ||
    colima_recovery "The runtime disk is attached to an unexpected Lima instance: $disk_attachment"
  disk_bytes=$(jq -er '.size | numbers | select(. > 0 and . <= 9007199254740991 and . == floor)' <<<"$disk_record") || {
    disk_bytes=unknown
    colima_recovery 'Cannot determine the actual runtime disk capacity.'
  }
}

verify_colima_disk_runtime() {
  # Colima 0.9.x and 0.10.x can format an unmarked disk on start, and only
  # delete --data removes a marked disk. Lima reports existence, not this ownership.
  local state_file=$colima_home/_store/$colima_context.json
  if [[ -n $disk_bytes ]]; then
    if [[ ! -f $state_file || -L $state_file ]] ||
      ! jq -es 'length == 1 and .[0].disk_formatted == true and .[0].disk_runtime == "docker"' "$state_file" >/dev/null; then
      colima_recovery 'The runtime disk is present without a verified Docker format marker. Starting could format it, and native delete --data may skip it.'
    fi
  elif [[ -e $state_file || -L $state_file ]]; then
    if [[ ! -f $state_file || -L $state_file ]] ||
      ! jq -es 'length == 1 and (.[0] | type == "object" and
        (.disk_formatted == null or .disk_formatted == false) and
        (.disk_runtime == null or .disk_runtime == "" or .disk_runtime == "docker"))' "$state_file" >/dev/null; then
      colima_recovery 'Colima metadata cannot be reconciled with the missing runtime disk.'
    fi
  fi
}

verify_saved_colima_runtime() {
  if [[ $vm_state != Absent ]]; then
    jq -e '.runtime == "docker"' <<<"$vm_record" >/dev/null ||
      colima_recovery "Profile '$colima_profile' does not report a Docker runtime with Kubernetes disabled."
  fi
}

verify_running_colima() {
  local info problem
  if ! info=$("${colima[@]}" status --json); then
    printf 'docker-env: Cannot read the running Colima status.\n' >&2
    return 1
  fi
  if ! problem=$(jq -ers --arg socket "unix://$colima_socket" '
    if length != 1 or (.[0] | type != "object") then error("expected one Colima status object")
    else .[0] |
      if (.runtime | type == "string" and length > 0) and .runtime != "docker" then
        "The running Colima runtime is not Docker."
      elif .kubernetes == true then
        "Kubernetes is running in the Colima profile."
      elif (.docker_socket | type == "string" and length > 0) and .docker_socket != $socket then
        "The running Colima VM reports a different Docker socket."
      elif .runtime == "docker" and .kubernetes == false and .docker_socket == $socket then ""
      else error("incomplete Colima runtime identity") end
    end
  ' <<<"$info"); then
    printf 'docker-env: Cannot interpret the running Colima runtime identity.\n' >&2
    return 1
  fi
  [[ -z $problem ]] && return 0
  printf 'docker-env: %s\n' "$problem" >&2
  return 1
}

colima_engine_available() {
  colima_context_matches || return 1
  docker --context "$colima_context" info --format '{{.Architecture}}' >/dev/null
}

require_colima_engine() {
  [[ $vm_state == Running ]] || colima_recovery 'Colima did not report a running VM after start.'
  verify_saved_colima_runtime
  verify_running_colima || colima_recovery 'Cannot verify the running Colima profile identity after start.'
  colima_engine_available ||
    die "Colima is running, but its Docker Engine is unavailable through '$colima_context'. Use colima status to inspect it or colima restart to explicitly restart the VM."
}

check_detached_profile() (
  [[ ! -e $colima_profile_dir ]] && return 0
  [[ -d $colima_profile_dir && -r $colima_profile_dir && -x $colima_profile_dir ]] ||
    colima_recovery 'Cannot inspect the detached profile configuration directory.'
  unset GLOBIGNORE
  shopt -s dotglob nullglob
  local -a contents=("$colima_profile_dir" "$colima_profile_dir"/*)
  (("${#contents[@]}" != 1)) || return 0
  # Without a VM, the only file we let confirmed native delete remove is
  # an owned Colima YAML with the Docker runtime line these releases emit.
  if [[ $1 == remove && ${#contents[@]} == 2 && ${contents[1]} == "$colima_config" &&
    -O $colima_profile_dir && -f $colima_config && -O $colima_config && ! -L $colima_config ]] &&
    LC_ALL=C awk '/^runtime:/ { count++; docker = ($0 == "runtime: docker") } END { exit !(count == 1 && docker) }' "$colima_config"; then
    return 0
  fi
  colima_recovery "Profile files remain at $colima_profile_dir without a VM. Review the saved configuration before a native resume or deletion."
)

colima_vm_resource_results() {
  jq -rs --arg cpu "$cpus" --arg memory "$memory" --argjson gib "$gib" '
    def result($request; $observed; $unit):
      if $request == "" then "not requested"
      elif ($observed | type) != "number" or $observed <= 0 then "unknown"
      elif $observed == (($request | tonumber) * $unit) then "matched"
      else "pending"
      end;
    (.[0] // {}) | [result($cpu; .cpus; 1), result($memory; .memory; $gib)] | @tsv
  ' <<<"$vm_record"
}

colima_vm_requirements_met() {
  [[ -n $cpus || -n $memory ]] || return 0
  local results cpu_result memory_result
  results=$(colima_vm_resource_results) || return 1
  IFS=$'\t' read -r cpu_result memory_result <<<"$results"
  [[ ($cpu_result == matched || $cpu_result == 'not requested') &&
    ($memory_result == matched || $memory_result == 'not requested') ]]
}

colima_disk_capacity_result() {
  if [[ -z $disk && -z $disk_min ]]; then
    printf 'not requested\n'
  elif [[ ! $disk_bytes =~ ^[0-9]+$ ]]; then
    printf 'unknown\n'
  elif [[ -n $disk ]] && ((disk_bytes == disk * gib)); then
    printf 'matched\n'
  elif [[ -z $disk ]] && ((disk_bytes >= disk_min * gib)); then
    printf 'satisfied\n'
  else
    printf 'pending\n'
  fi
}

colima_disk_requirement_met() {
  [[ -n $disk || -n $disk_min ]] || return 0
  [[ $disk_attachment == "$colima_context" ]] || return 1
  local result
  result=$(colima_disk_capacity_result) || return 1
  [[ $result == matched || $result == satisfied ]]
}

colima_runtime_disk_id() {
  local path=$colima_disk_dir/datadisk
  [[ -f $path && ! -L $path ]] && stat -f '%d:%i' "$path"
}

start_colima() {
  local native_disk='' configured_disk new_disk=false
  local previous_disk_bytes=$disk_bytes previous_disk_id='' current_disk_id
  local -a command=("${colima[@]}" start --activate=false --ssh-config=false --kubernetes=false)
  if [[ $vm_state == Running ]]; then
    if [[ -n $disk || -n $disk_min ]]; then
      read_colima_disk
      verify_colima_disk_runtime
    fi
    if ! colima_vm_requirements_met || ! colima_disk_requirement_met; then
      colima_recovery "The running VM does not satisfy all resource requests, or a request cannot be verified. Inspect with colima status, then stop and start explicitly to apply changes. For a legacy disk, remove the disk setting or use --no-config."
    fi
    require_colima_engine
    printf "Colima profile '%s' is already running and its Docker Engine is reachable.\n" "$colima_profile"
    return
  fi

  if [[ -n $previous_disk_bytes ]]; then
    previous_disk_id=$(colima_runtime_disk_id) ||
      colima_recovery 'Cannot identify the existing runtime disk file. Inspect the disk before starting.'
  fi
  if [[ $vm_state == Absent ]]; then
    check_detached_profile start
    if [[ -n $disk_bytes ]]; then
      ((disk_bytes % gib == 0)) ||
        colima_recovery 'The retained disk capacity is not a whole number of GiB. Inspect and back up the disk before recovery.'
      native_disk=$((disk_bytes / gib))
      # Colima's first start can attach an existing disk, but cannot expand it.
      if [[ -n $disk && $disk != "$native_disk" ]] ||
        [[ -n $disk_min && $native_disk -lt $disk_min ]]; then
        colima_recovery "The retained disk is ${native_disk} GiB. Reuse it with colima start --disk $native_disk, then run colima stop and colima start with the desired capacity, using the same configuration selection. Shrinking is unsupported."
      fi
    else
      new_disk=true
      native_disk=${disk:-${disk_min:-$colima_default_disk}}
    fi
    command+=(--runtime docker --template=false)
  else
    [[ $vm_state == Stopped ]] || colima_recovery 'Cannot start from the reported VM state.'
    [[ -s $colima_config ]] || colima_recovery 'Cannot find the saved VM configuration.'
    if [[ -n $disk || -n $disk_min ]]; then
      [[ -n $disk_bytes ]] ||
        colima_recovery 'A disk request requires a separate runtime disk. Remove the disk setting, omit --disk, or use --no-config.'
      native_disk=${disk:-$disk_min}
      if ((native_disk * gib < disk_bytes)); then
        [[ -z $disk ]] || colima_recovery 'The exact disk request would shrink the Docker data disk.'
        ((disk_bytes % gib == 0)) ||
          colima_recovery 'Cannot express the existing disk capacity in whole GiB. Inspect first or omit the minimum with --no-config.'
        # Passing the actual size overrides conflicting user-edited Colima settings.
        native_disk=$((disk_bytes / gib))
      fi
      if ((native_disk * gib > disk_bytes)); then
        configured_disk=$(jq -er '.disk | numbers | select(. > 0 and . <= 9007199254740991 and . == floor)' <<<"$vm_record") ||
          colima_recovery 'Cannot verify the recorded Colima disk size for expansion.'
        # Native resume only attempts expansion above the recorded instance size.
        ((native_disk * gib > configured_disk)) ||
          colima_recovery 'The requested increase does not exceed the recorded Colima disk size. Review the recorded and actual sizes before recovery.'
        limactl disk resize --help >/dev/null ||
          colima_recovery 'This Lima version does not support disk expansion.'
      fi
    fi
  fi
  if [[ -n $native_disk ]]; then command+=(--disk "$native_disk"); fi
  if [[ -n $cpus ]]; then command+=(--cpus "$cpus"); fi
  if [[ -n $memory ]]; then command+=(--memory "$memory"); fi

  if ! "${command[@]}"; then
    read_colima_vm
    read_colima_disk
    colima_recovery 'Colima start failed. The VM, disk, or configuration may remain from this attempt.'
  fi
  read_colima_vm
  read_colima_disk
  verify_colima_disk_runtime
  if [[ -n $previous_disk_id ]]; then
    current_disk_id=$(colima_runtime_disk_id) ||
      colima_recovery 'Cannot verify the existing runtime disk after start.'
    if [[ $current_disk_id != "$previous_disk_id" || $disk_attachment != "$colima_context" ]] ||
      ((disk_bytes < previous_disk_bytes)); then
      colima_recovery 'The existing runtime disk was replaced, reduced, or is not attached after start.'
    fi
  fi
  if [[ $new_disk == true && -z $disk && -z $disk_min ]]; then
    [[ $disk_bytes == "$((colima_default_disk * gib))" && $disk_attachment == "$colima_context" ]] ||
      colima_recovery "The new Docker data disk does not match the $colima_default_disk GiB default."
  fi
  if ! colima_vm_requirements_met || ! colima_disk_requirement_met; then
    colima_recovery 'Colima started without satisfying the requested CPU, memory, or disk condition.'
  fi
  require_colima_engine
}

stop_colima() {
  [[ $vm_state != Stopped ]] || return 0
  [[ $vm_state == Running ]] || die "Cannot stop '$colima_profile' from state '$vm_state'."
  protect_active_colima_context
  # Native status checks the running VM independently of Docker Engine access.
  # If the identity is unavailable, saved configuration alone cannot authorize stop.
  verify_running_colima ||
    colima_recovery "Cannot safely stop the VM. Inspect it with colima --profile $colima_profile status --json before manual recovery."
  "${colima[@]}" stop
  read_colima_vm
  [[ $vm_state == Stopped ]] || die "Colima did not report '$colima_profile' stopped."
}

show_colima() {
  local records lima_record root_disk='' stored_disk='unknown'
  local results cpu_result memory_result disk_result
  show_colima_config
  printf 'VM state: %s\n' "$vm_state"
  results=$(colima_vm_resource_results) || colima_recovery 'Cannot interpret the VM allocation.'
  IFS=$'\t' read -r cpu_result memory_result <<<"$results"
  if [[ -n $vm_record ]]; then
    # Colima list falls back to the Lima root disk when its saved size is
    # unavailable. An equal result is ambiguous; report that size as unknown.
    if records=$(limactl list --json "$colima_context") &&
      lima_record=$(colima_record "$colima_context" <<<"$records"); then
      root_disk=$(jq -r '.disk | numbers | select(. > 0)' <<<"$lima_record")
    fi
    if [[ -n $root_disk ]]; then
      stored_disk=$(jq -r --argjson root "$root_disk" --argjson gib "$gib" '
        .disk | if type == "number" and . > 0 and . != $root then "\(. / $gib) GiB" else "unknown" end
      ' <<<"$vm_record")
    fi
    jq -r --argjson gib "$gib" --arg cpu_result "$cpu_result" --arg memory_result "$memory_result" '
      def capacity: if type == "number" and . > 0 then "\(. / $gib) GiB" else "unknown" end;
      "Recorded runtime: \(.runtime // "unknown")\nArchitecture: \(.arch // "unknown")\nVM-defined vCPUs: \(.cpus | if type == "number" and . > 0 then . else "unknown" end) [\($cpu_result)]\nVM-defined memory: \(.memory | capacity) [\($memory_result)]"
    ' <<<"$vm_record"
  else
    printf 'Recorded runtime: unknown\nArchitecture: unknown\n'
    printf 'VM-defined vCPUs: unknown [%s]\nVM-defined memory: unknown [%s]\n' "$cpu_result" "$memory_result"
  fi
  printf 'Colima recorded disk setting: %s\n' "$stored_disk"
  if [[ $vm_state == Absent && -e $colima_profile_dir ]]; then
    printf 'Profile directory remains: %s\n' "$colima_profile_dir"
  fi
  if [[ $vm_state == Running ]]; then
    if ! verify_running_colima; then
      printf 'Live runtime identity: unverified\nDocker Engine: unchecked\n'
    else
      printf 'Live runtime identity: verified Docker, Kubernetes disabled, dedicated socket\n'
      if command -v docker >/dev/null && colima_engine_available; then
        printf 'Docker Engine: reachable\n'
      else
        printf 'Docker Engine: unavailable\n'
      fi
    fi
  else
    printf 'Live runtime identity: unavailable\nDocker Engine: unchecked\n'
  fi
  read_colima_disk
  disk_result=$(colima_disk_capacity_result)
  if [[ -n $disk_bytes ]]; then
    jq -n --argjson bytes "$disk_bytes" --argjson gib "$gib" --arg result "$disk_result" -r \
      '"Separate runtime disk: \($bytes / $gib) GiB (\($bytes) bytes) [\($result)]"'
    printf 'Lima disk attachment: %s\n' "${disk_attachment:-not attached}"
  else
    printf 'Separate runtime disk: absent [%s]\n' "$disk_result"
  fi
  if [[ $vm_state == Absent ]]; then verify_colima_disk_runtime; fi
}

remove_colima() {
  local previous_disk_bytes
  local -a command=("${colima[@]}" delete)
  [[ $vm_state != Running ]] || die "Stop '$colima_profile' before removing it."
  [[ $vm_state == Stopped || $vm_state == Absent ]] || colima_recovery 'Cannot remove from the reported VM state.'
  read_colima_disk
  verify_colima_disk_runtime
  if [[ $vm_state == Absent && ! -e $colima_profile_dir && ($delete_data == false || -z $disk_bytes) ]]; then
    printf "No VM or profile configuration to remove for '%s'.\n" "$colima_profile"
    if [[ -n $disk_bytes ]]; then printf 'The retained Docker data disk remains.\n'; fi
    return
  fi
  if [[ $vm_state == Absent ]]; then check_detached_profile remove; fi
  protect_active_colima_context
  previous_disk_bytes=$disk_bytes
  if [[ $delete_data == true ]]; then
    printf 'This can delete Docker images, containers, volumes, build cache, source code, settings, and development data.\n' >&2
    command+=(--data)
  elif [[ -n $disk_bytes ]]; then
    printf 'Colima normally retains the separate Docker data disk. The VM and its local files will be removed.\n' >&2
  elif [[ $vm_state == Stopped ]]; then
    printf 'No separate runtime disk was found. Removing this VM can also delete all of its Docker data.\n' >&2
  fi
  if ! "${command[@]}"; then
    read_colima_vm
    read_colima_disk
    colima_recovery 'Colima delete did not complete. Use the recovery instructions for the remaining state.'
  fi
  read_colima_vm
  read_colima_disk
  [[ $vm_state == Absent && ! -e $colima_profile_dir && ! -L $colima_profile_dir ]] ||
    colima_recovery 'The VM or profile directory remains. Deletion may have been declined or incomplete.'
  if [[ $delete_data == true ]]; then
    [[ -z $disk_bytes ]] || colima_recovery 'The runtime disk remains. Colima did not complete data removal.'
    verify_colima_disk_runtime
  elif [[ $previous_disk_bytes != "$disk_bytes" ]]; then
    colima_recovery 'The runtime disk state changed during ordinary removal.'
  elif [[ -n $disk_bytes ]]; then
    printf 'The separate runtime disk remains.\n'
  fi
}

colima_main() (
  local operation=$1 option version seen_options=' '
  local config_path_arg='' no_config=false
  local environment_context=${DOCKER_CONTEXT:-}
  shift
  local disk='' disk_min='' cpus='' memory='' delete_data=false
  while (($#)); do
    option=$1
    remember_option "$option"
    case $option in
      --disk | --cpus | --memory)
        [[ $operation == start || $operation == config ]] ||
          die "$option is valid only for colima start or config."
        need_value "$@"
        validate_cli_setting "colima.${option#--}" "$option" "$2"
        case $option in
          --disk) disk=$2 ;;
          --cpus) cpus=$2 ;;
          --memory) memory=$2 ;;
        esac
        shift 2
        ;;
      --data)
        [[ $operation == remove ]] || die "$option is valid only for colima remove."
        delete_data=true
        shift
        ;;
      --config)
        need_value "$@"
        config_path_arg=$2
        shift 2
        ;;
      --no-config)
        no_config=true
        shift
        ;;
      *) die "Unknown option or argument for colima $operation: $option" ;;
    esac
  done

  load_environment_config
  case $operation in
    start | status | config) resolve_colima_config ;;
  esac
  if [[ $operation == config ]]; then
    show_colima_config
    return
  fi

  [[ $(uname -s) == Darwin ]] || die 'Colima management is supported only on macOS.'
  command -v colima >/dev/null || die 'Colima is not installed. Install Colima manually before using this command.'
  version=$(colima --version) || die 'Cannot read the installed Colima version.'
  if [[ ! $version =~ ^colima\ version\ v?([0-9]+)\.([0-9]+)\.[0-9]+$ ]]; then
    die "Cannot identify Colima's version: $version"
  fi
  if ((10#${BASH_REMATCH[1]} == 0 && 10#${BASH_REMATCH[2]} < 9)); then
    die 'Colima 0.9.0 or newer is required for dedicated runtime disks and delete --data.'
  fi
  command -v limactl >/dev/null || die 'Lima CLI (limactl) is required for Colima disk inspection.'
  command -v jq >/dev/null || die 'jq is required to read Colima and Lima JSON output.'
  colima_paths
  if [[ -n ${LIMA_HOME:-} && ${LIMA_HOME%/} != "$colima_home/_lima" ]]; then
    die 'LIMA_HOME points outside the Colima configuration home.'
  fi
  export LIMA_HOME=$colima_home/_lima
  local state_path colima_config=$colima_profile_dir/colima.yaml
  local colima_vm_dir=$LIMA_HOME/$colima_context colima_disk_dir=$LIMA_HOME/_disks/$colima_context
  # Native start, resize and delete can follow links before writing to these paths.
  for state_path in "$colima_config" "$colima_home/_store" "$LIMA_HOME" "$colima_vm_dir" "$colima_vm_dir/lima.yaml" \
    "$LIMA_HOME/_disks" "$colima_disk_dir" "$colima_disk_dir/datadisk"; do
    [[ ! -L $state_path ]] || die "Refusing a symbolic link in the dedicated Colima state: $state_path"
  done
  if [[ -e $LIMA_HOME && (! -d $LIMA_HOME || ! -r $LIMA_HOME || ! -x $LIMA_HOME) ]]; then
    die 'Cannot inspect the Colima Lima home.'
  fi
  unset DOCKER_CONTEXT DOCKER_HOST COLIMA_PROFILE COLIMA_SAVE_CONFIG
  local -a colima=(colima --profile "$colima_profile")
  local vm_record='' vm_state disk_bytes=unknown disk_attachment=''
  read_colima_vm

  if [[ $operation == status ]]; then
    show_colima
    return
  fi
  if [[ $vm_state == Absent ]]; then
    case $operation in
      stop)
        printf "No VM to stop for Colima profile '%s'.\n" "$colima_profile"; return
        ;;
      restart) die "Colima profile '$colima_profile' does not exist. Use colima start to create it." ;;
    esac
  fi
  command -v docker >/dev/null || die 'Docker CLI is required to verify the dedicated context.'
  if [[ $operation == start && $vm_state == Running ]]; then
    start_colima
    return
  fi
  verify_saved_colima_runtime
  # Colima regenerates its SSH include even with ~/.ssh/config changes disabled.
  [[ ! -L $colima_home/ssh_config ]] ||
    die 'Refusing a symbolic link at the SSH configuration generated by Colima.'
  verify_colima_context
  if [[ $operation == start || $operation == restart ]]; then
    read_colima_disk
    verify_colima_disk_runtime
  fi

  case $operation in
    start) start_colima ;;
    stop) stop_colima ;;
    restart)
      if [[ $vm_state == Running ]]; then
        # Check restart prerequisites before stopping an existing running VM.
        [[ -s $colima_config ]] || colima_recovery 'Cannot find the saved VM configuration.'
        stop_colima
      fi
      [[ $vm_state == Stopped ]] || die "Cannot restart '$colima_profile' from state '$vm_state'."
      start_colima
      ;;
    remove) remove_colima ;;
  esac
)

docker_main() {
  local operation=$1
  shift
  local username=developer dev_home identity_suffix='' option seen_options=' '
  local config_path_arg='' no_config=false
  ubuntu=26.04
  platform=
  uid=1000
  gid=1000
  workspace=
  ssh_port=
  ssh_bind=127.0.0.1
  public_key=
  identity=
  agent=-a
  local context='' pull=false no_cache=false
  local ca_cert=''
  local -a docker=(docker) build
  while (($#)); do
    option=$1
    remember_option "$option"
    case $option in
      --context | --ubuntu | --platform | --user | --uid | --gid)
        need_value "$@"
        validate_cli_setting "docker.${option#--}" "$option" "$2"
        case $option in
          --context) context=$2 ;;
          --ubuntu) ubuntu=$2 ;;
          --platform) platform=$2 ;;
          --user) username=$2 ;;
          --uid) uid=$2 ;;
          --gid) gid=$2 ;;
        esac
        shift 2
        ;;
      --workspace | --ssh-port | --ssh-bind | --ssh-public-key)
        [[ $operation == create || $operation == config ]] || die "$option is valid only for create or config."
        need_value "$@"
        case $option in
          --workspace) workspace=$2 ;;
          --ssh-port)
            validate_cli_setting docker.ssh_port "$option" "$2"
            ssh_port=$2
            ;;
          --ssh-bind)
            validate_cli_setting docker.ssh_bind "$option" "$2"
            ssh_bind=$2
            ;;
          --ssh-public-key) public_key=$2 ;;
        esac
        shift 2
        ;;
      --identity-file)
        [[ $operation == ssh || $operation == config ]] || die "$option is valid only for ssh or config."
        need_value "$@"
        identity=$2
        shift 2
        ;;
      --forward-agent)
        [[ $operation == ssh ]] || die "$option is valid only for ssh."
        agent=-A
        shift
        ;;
      --pull | --no-cache)
        [[ $operation == build ]] || die "$option is valid only for build."
        case $option in
          --pull) pull=true ;;
          --no-cache) no_cache=true ;;
        esac
        shift
        ;;
      --ca-cert | --no-ca-cert)
        [[ $operation == build || $operation == config ]] || die "$option is valid only for build or config."
        if [[ $option == --ca-cert ]]; then
          need_value "$@"
          ca_cert=$2
          if [[ $ca_cert != /* ]]; then ca_cert=${PWD%/}/$ca_cert; fi
          [[ $ca_cert != *[[:cntrl:]]* ]] || die 'The CA path cannot contain control characters.'
          shift
        fi
        shift
        ;;
      --config)
        need_value "$@"
        config_path_arg=$2
        shift 2
        ;;
      --no-config)
        no_config=true
        shift
        ;;
      *) die "Unknown option for $operation: $option" ;;
    esac
  done

  if [[ $seen_options == *' --ca-cert '* && $seen_options == *' --no-ca-cert '* ]]; then
    die '--ca-cert and --no-ca-cert cannot be used together.'
  fi
  load_environment_config
  resolve_docker_config
  if [[ -n $identity ]]; then
    if [[ $identity != /* ]]; then identity=${PWD%/}/$identity; fi
    valid_ssh_identity_path "$identity" ||
      die 'The SSH identity path cannot contain control characters or OpenSSH expansions.'
  fi
  dev_home=/home/$username
  if [[ $username != developer ]]; then
    identity_suffix=-user-$username-u$uid-g$gid
  elif [[ $uid != 1000 || $gid != 1000 ]]; then
    identity_suffix=-u$uid-g$gid
  fi
  # Both supported architecture suffixes have the same width. The Linux hostname
  # limit applies to the whole generated name, including the repository prefix.
  local longest_name=docker-ubuntu-$ubuntu-arm64$identity_suffix
  (("${#longest_name}" <= 64)) ||
    die 'The container hostname would exceed 64 bytes. Use a shorter username or UID/GID.'

  local host_os native endpoint=''
  host_os=$(uname -s)
  if [[ $host_os == Darwin && -z $context ]]; then
    context=$colima_context
  fi
  if [[ $operation == config ]]; then
    if [[ -n $platform ]]; then derive_docker_target; fi
    show_docker_config
    return
  fi

  ca_temp='' ca_snapshot='' ca_digest='' ca_build_pid=''
  if [[ $operation == build && -n $ca_cert ]]; then prepare_ca_build; fi

  command -v docker >/dev/null || die 'Docker CLI is required.'
  if [[ -n $context ]]; then
    unset DOCKER_HOST DOCKER_CONTEXT
    docker+=(--context "$context")
  fi
  if [[ $host_os == Darwin && $context == "$colima_context" ]]; then
    colima_paths
    endpoint=$(colima_context_endpoint) || colima_connection_error
    [[ $endpoint == "unix://$colima_socket" ]] ||
      die "Docker context '$context' points outside the dedicated Colima profile."
  fi
  if ! native=$("${docker[@]}" info --format '{{.Architecture}}'); then
    if [[ $host_os == Darwin && $context == "$colima_context" ]]; then
      colima_connection_error
    fi
    if [[ -n $context ]]; then
      die "Cannot connect to Docker context '$context'."
    fi
    die 'Cannot connect to the configured Docker Engine.'
  fi
  build=("${docker[@]}" build)
  if [[ $pull == true ]]; then build+=(--pull); fi
  if [[ $no_cache == true ]]; then build+=(--no-cache); fi
  if [[ -z $platform ]]; then
    case $native in
      x86_64 | amd64) platform=linux/amd64 ;;
      aarch64 | arm64) platform=linux/arm64 ;;
      *) die "Unsupported Docker Engine architecture: $native. Specify --platform for an available target." ;;
    esac
  fi
  derive_docker_target
  label=io.github.wonmin82.dockerfiles
  label_fields="{{index .Config.Labels \"$label.managed\"}}|{{index .Config.Labels \"$label.ubuntu\"}}"
  label_fields+="|{{index .Config.Labels \"$label.architecture\"}}|{{index .Config.Labels \"$label.uid\"}}"
  label_fields+="|{{index .Config.Labels \"$label.gid\"}}|{{index .Config.Labels \"$label.dotfiles-revision\"}}"
  label_fields+="|{{index .Config.Labels \"$label.user\"}}"

  case $operation in
    build) build_image ;;
    create) create_container ;;
    start)
      require_container
      if [[ $container_state != running ]]; then
        "${docker[@]}" container start "$container_id" ||
          die "Could not start $container_name. Check Docker's error, including any SSH port conflict."
        printf 'Startup requested for %s. SSH availability depends on sshd initialization.\n' "$container_name"
      fi
      ;;
    stop)
      require_container
      case $container_state in
        created | exited | dead) ;;
        *) "${docker[@]}" container stop "$container_id" ;;
      esac
      ;;
    restart)
      require_container
      case $container_state in
        created | exited | dead) "${docker[@]}" container start "$container_id" ;;
        *) "${docker[@]}" container restart "$container_id" ;;
      esac
      printf 'Startup requested for %s. SSH availability depends on sshd initialization.\n' "$container_name"
      ;;
    ssh) connect_ssh ;;
    shell)
      require_running
      exec_command=("${docker[@]}" container exec -i --user "$username:$username" --workdir "$dev_home"
        --env "HOME=$dev_home" --env "USER=$username" --env "LOGNAME=$username")
      if [[ -t 0 && -t 1 ]]; then
        exec_command+=(-t)
      fi
      exec "${exec_command[@]}" "$container_id" /bin/bash -c '
        ca_environment=()
        if [[ -e /etc/dockerfiles/custom-ca.env ]]; then
          mapfile -t ca_environment </etc/dockerfiles/custom-ca.env || exit 1
        fi
        exec /usr/bin/env "${ca_environment[@]}" /bin/zsh -l
      '
      ;;
    status) show_status ;;
    remove) remove_container ;;
    remove-image) remove_image ;;
  esac
}

colima_connection_error() {
  printf "docker-env: Cannot connect to Docker context '%s'.\n\n" "$colima_context" >&2
  printf 'Start the dedicated Colima environment first:\n  ./scripts/docker-env.sh colima start\n' >&2
  exit 1
}

case ${1:-} in
  -h | --help)
    (($# == 1)) || die 'Help does not accept additional arguments.'
    usage
    exit 0
    ;;
  colima | docker)
    target=$1; shift
    ;;
  '') die 'A target is required. See --help.' ;;
  *) die "Unknown target: $1. See --help." ;;
esac

case ${1:-} in
  -h | --help | help)
    (($# == 1)) || die 'Help does not accept additional arguments.'
    if [[ $target == colima ]]; then colima_usage; else docker_usage; fi
    exit 0
    ;;
  '') die "A command is required. See $target --help." ;;
esac

operation=$1
shift
case $target:$operation in
  colima:start | colima:stop | colima:restart | colima:status | colima:remove | colima:config) ;;
  docker:build | docker:create | docker:start | docker:stop | docker:restart | docker:status | docker:remove | docker:remove-image | docker:ssh | docker:shell | docker:config) ;;
  *) die "Unknown command for $target: $operation. See $target --help." ;;
esac

if (($# == 1)) && [[ $1 == -h || $1 == --help ]]; then
  if [[ $target == colima ]]; then colima_usage "$operation"; else docker_usage "$operation"; fi
  exit 0
fi

repo_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=scripts/docker-env-config.sh
source "$repo_dir/scripts/docker-env-config.sh"
if [[ $target == colima ]]; then colima_main "$operation" "$@"; else docker_main "$operation" "$@"; fi
