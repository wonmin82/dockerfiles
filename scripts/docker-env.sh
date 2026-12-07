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
  colima    Manage the dedicated Colima VM (macOS only)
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

colima_usage() {
  if [[ -z ${1:-} ]]; then
    cat <<'HELP'
Usage: docker-env.sh colima <command> [options]

Commands:
  start     Create or start the dedicated VM
  stop      Stop the VM
  restart   Restart an existing VM
  status    Show the VM and runtime disk state
  remove    Delete the stopped VM, optionally including its Docker data
  help      Show this help
HELP
    printf '\nProfile: %s. Docker context: %s. macOS only.\n' "$colima_profile" "$colima_context"
    return
  fi
  case $1 in
    start)
      printf 'Usage: docker-env.sh colima start [--disk SIZE] [--cpus COUNT] [--memory SIZE]\n\n'
      printf '  --disk SIZE     Docker data disk in GiB (default for new disks: %s)\n' "$colima_default_disk"
      printf '  --cpus COUNT    Number of vCPUs (Colima default for a new VM)\n'
      printf '  --memory SIZE   Memory in GiB (Colima default for a new VM)\n'
      printf '\nA stopped VM keeps its existing settings unless a resource is specified. Disk changes only expand the disk.\n'
      ;;
    remove)
      printf 'Usage: docker-env.sh colima remove [--data]\n\n'
      printf '  --data   Also remove Docker data. Colima prompts for confirmation.\n'
      ;;
    *)
      printf 'Usage: docker-env.sh colima %s\n\n' "$1"
      printf 'Profile: %s. This command takes no options.\n' "$colima_profile"
      ;;
  esac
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
  status        Show the image tag and container state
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
  case ${1:-} in
    '') printf '\nRun a command with --help to see its specific options.\n' ;;
    build)
      cat <<'HELP'

  --pull               Check for a newer base image
  --no-cache           Rebuild image layers
HELP
      ;;
    create)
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
    ssh)
      cat <<'HELP'

  --identity-file PATH  Restrict authentication to the supplied identity (default: OpenSSH selection)
  --forward-agent       Forward the local SSH agent (default: off)
HELP
      ;;
  esac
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

valid_bind() {
  local address=$1 part
  if [[ $address =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
    local -a parts
    IFS=. read -r -a parts <<<"$address"
    for part in "${parts[@]}"; do
      ((10#$part <= 255)) || return 1
    done
  else
    # Docker validates IPv6 compression and address scope when publishing.
    [[ $address == *:* && $address =~ ^[0-9a-fA-F:.]+$ ]]
  fi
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

build_image() (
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
  "${build[@]}" --platform "$platform" --tag "$image_tag" \
    --build-arg "UBUNTU_VERSION=$ubuntu" --build-arg "DEV_USER=$username" --build-arg "DEV_UID=$uid" \
    --build-arg "DEV_GID=$gid" --build-arg "DOTFILES_REVISION=$revision" "$repo_dir"
)

physical_directory() {
  # Preserve trailing newlines so the caller can reject them instead of mounting a different path.
  (CDPATH='' cd -P -- "$1" && pwd -P && printf '.')
}

workspace_path() {
  local path home storage ancestor
  [[ -d $workspace ]] || die "Workspace is not an existing directory: $workspace"
  path=$(physical_directory "$workspace") || die "Cannot resolve workspace: $workspace"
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
  [[ -f $public_key && -r $public_key ]] || die "Cannot read public key file: $public_key"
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
    die "Not a single supported OpenSSH public key: $public_key"
  fi
  chmod 0644 "$temp/key"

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
    [[ -f $identity && -r $identity ]] || die "Cannot read SSH identity file: $identity"
    command+=(-i "$identity" -o IdentitiesOnly=yes)
  fi
  exec "${command[@]}" -- "$target"
}

show_status() {
  get_image
  get_container
  printf 'Ubuntu: %s\nArchitecture: %s\nUser: %s\nUID: %s\nGID: %s\nHome: %s\n' \
    "$ubuntu" "$platform" "$username" "$uid" "$gid" "$dev_home"
  printf 'Image %s: %s\n' "$image_tag" "${image_id:-absent}"
  printf 'Container %s: %s\n' "$container_name" "${container_state:-absent}"
  if [[ -n $container_id ]]; then
    printf '  ID: %s\n  Image in use: %s\n' "$container_id" "$container_image"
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
  mounts=$("${docker[@]}" container inspect \
    --format '{{range .Mounts}}{{if and (eq .Type "bind") (eq .Destination "/workspace")}}{{printf "%q" .Source}}{{end}}{{end}}' \
    "$container_id")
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
  local records disk_record attachment
  disk_bytes=unknown
  disk_record=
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
  attachment=$(jq -er '.instance | strings' <<<"$disk_record") || colima_recovery 'Cannot determine which VM uses the runtime disk.'
  [[ -z $attachment || ($attachment == "$colima_context" && $vm_state != Absent) ]] ||
    colima_recovery "The runtime disk is attached to an unexpected Lima instance: $attachment"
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

start_colima() {
  local requested_disk=$disk configured_disk
  local -a command=("${colima[@]}" start --activate=false --ssh-config=false --kubernetes=false)
  if [[ $vm_state == Running ]]; then
    [[ -z $disk && -z $cpus && -z $memory ]] ||
      die "Stop '$colima_profile' before requesting resource changes."
    require_colima_engine
    printf "Colima profile '%s' is already running and its Docker Engine is reachable.\n" "$colima_profile"
    return
  fi
  if [[ $vm_state == Absent ]]; then
    check_detached_profile start
    # A reusable runtime disk is not resized by Colima's first-start path.
    if [[ -n $disk_bytes ]]; then
      ((disk_bytes % gib == 0)) || die 'The retained disk capacity is not a whole number of GiB.'
      requested_disk=$((disk_bytes / gib))
      [[ -z $disk || $disk == "$requested_disk" ]] ||
        die 'Start with the retained disk first. Stop the VM before requesting an expansion.'
    else
      requested_disk=${disk:-$colima_default_disk}
    fi
    command+=(--runtime docker --template=false)
  else
    [[ $vm_state == Stopped ]] || colima_recovery 'Cannot start from the reported VM state.'
    [[ -s $colima_config ]] || colima_recovery 'Cannot find the saved VM configuration.'
    if [[ -n $disk ]]; then
      [[ -n $disk_bytes ]] || die 'Disk expansion requires a separate Colima runtime disk.'
      ((disk * gib >= disk_bytes)) || die 'The requested disk size would shrink the Docker data disk.'
      configured_disk=$(jq -er '.disk | numbers | select(. > 0 and . <= 9007199254740991 and . == floor)' <<<"$vm_record") ||
        die 'Cannot determine the configured disk size.'
      # Colima decides whether to resize from its saved instance size.
      if ((disk * gib != disk_bytes && disk * gib <= configured_disk)); then
        die 'Colima cannot expand to that size from its recorded disk configuration.'
      fi
      if ((disk * gib > disk_bytes)); then
        limactl disk resize --help >/dev/null || die 'This Lima version does not support disk expansion.'
      fi
    fi
  fi
  if [[ -n $requested_disk ]]; then command+=(--disk "$requested_disk"); fi
  if [[ -n $cpus ]]; then command+=(--cpus "$cpus"); fi
  if [[ -n $memory ]]; then command+=(--memory "$memory"); fi

  if ! "${command[@]}"; then
    read_colima_vm
    read_colima_disk
    colima_recovery 'Colima start failed. The VM, disk, or configuration may remain from this attempt.'
  fi
  read_colima_vm
  require_colima_engine

  if [[ -n $requested_disk ]]; then
    read_colima_disk
    [[ $disk_bytes == "$((requested_disk * gib))" ]] ||
      die "Colima started without applying the requested ${requested_disk} GiB Docker data disk."
    verify_colima_disk_runtime
  fi
  if ! jq -e --arg cpu "$cpus" --arg memory "$memory" --argjson gib "$gib" '
    ($cpu == "" or .cpus == ($cpu | tonumber)) and
    ($memory == "" or .memory == (($memory | tonumber) * $gib))
  ' <<<"$vm_record" >/dev/null; then
    die 'Colima started without applying the requested CPU or memory setting.'
  fi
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
  printf 'Profile: %s\nVM state: %s\nDocker context: %s\n' "$colima_profile" "$vm_state" "$colima_context"
  if [[ -n $vm_record ]]; then
    jq -r --argjson gib "$gib" '
      def capacity: if type == "number" and . > 0 then "\(. / $gib) GiB" else "unknown" end;
      "Runtime: \(.runtime // "unknown")\nArchitecture: \(.arch // "unknown")\nCPU: \(.cpus // "unknown")\nMemory: \(.memory | capacity)\nConfigured disk: \(.disk | capacity)"
    ' <<<"$vm_record"
  fi
  if [[ $vm_state == Absent && -e $colima_profile_dir ]]; then
    printf 'Profile directory remains: %s\n' "$colima_profile_dir"
  elif [[ $vm_state == Running ]]; then
    if ! verify_running_colima; then
      printf 'Docker Engine: unchecked because the running Colima identity could not be verified\n'
    elif command -v docker >/dev/null && colima_engine_available; then
      printf 'Docker Engine: reachable\n'
    else
      printf 'Docker Engine: unavailable\n'
    fi
  fi
  read_colima_disk
  if [[ -n $disk_bytes ]]; then
    jq -n --argjson bytes "$disk_bytes" --argjson gib "$gib" -r \
      '"Separate runtime disk: \($bytes / $gib) GiB (\($bytes) bytes)"'
  else
    printf 'Separate runtime disk: absent\n'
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
  local environment_context=${DOCKER_CONTEXT:-}
  shift
  local disk='' cpus='' memory='' delete_data=false
  while (($#)); do
    option=$1
    remember_option "$option"
    case $option in
      --disk | --cpus | --memory)
        [[ $operation == start ]] || die "$option is valid only for colima start."
        need_value "$@"
        # This bound keeps the largest GiB value exact in the JSON capacity checks.
        if [[ ! $2 =~ ^[1-9][0-9]{0,6}$ ]] || (($2 > 8388607)); then
          die "$option must be a positive integer no greater than 8388607."
        fi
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
      *) die "Unknown option or argument for colima $operation: $option" ;;
    esac
  done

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
  local vm_record vm_state disk_bytes=unknown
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

docker_main() (
  local operation=$1
  shift
  repo_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
  local username='' dev_home identity_suffix='' option seen_options=' '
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
  local -a docker=(docker) build
  while (($#)); do
    option=$1
    remember_option "$option"
    case $option in
      --context)
        need_value "$@"
        context=$2
        shift 2
        ;;
      --user)
        need_value "$@"
        bash "$repo_dir/scripts/setup.sh" validate-user "$2"
        username=$2
        shift 2
        ;;
      --ubuntu | --platform | --uid | --gid)
        need_value "$@"
        case $option in
          --ubuntu)
            [[ $2 == 24.04 || $2 == 26.04 ]] || die "Unsupported Ubuntu version: $2"
            ubuntu=$2
            ;;
          --platform)
            [[ $2 == linux/arm64 || $2 == linux/amd64 ]] || die "Unsupported platform: $2"
            platform=$2
            ;;
          --uid)
            valid_id "$2" || die "Invalid UID: $2"
            uid=$2
            ;;
          --gid)
            valid_id "$2" || die "Invalid GID: $2"
            gid=$2
            ;;
        esac
        shift 2
        ;;
      --workspace | --ssh-port | --ssh-bind | --ssh-public-key)
        [[ $operation == create ]] || die "$option is valid only for create."
        need_value "$@"
        case $option in
          --workspace) workspace=$2 ;;
          --ssh-port)
            valid_port "$2" || die "Invalid SSH port: $2"
            ssh_port=$2
            ;;
          --ssh-bind)
            valid_bind "$2" || die "Invalid SSH bind address: $2"
            ssh_bind=$2
            ;;
          --ssh-public-key) public_key=$2 ;;
        esac
        shift 2
        ;;
      --identity-file)
        [[ $operation == ssh ]] || die "$option is valid only for ssh."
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
      *) die "Unknown option for $operation: $option" ;;
    esac
  done

  username=${username:-developer}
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

  command -v docker >/dev/null || die 'Docker CLI is required.'
  local host_os native endpoint
  host_os=$(uname -s)
  if [[ $host_os == Darwin && -z $context ]]; then
    context=$colima_context
  fi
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
  arch=${platform#linux/}
  if [[ -z $ssh_port ]]; then
    case $ubuntu-$arch in
      26.04-arm64) ssh_port=11022 ;;
      26.04-amd64) ssh_port=12022 ;;
      24.04-arm64) ssh_port=13022 ;;
      24.04-amd64) ssh_port=14022 ;;
    esac
  fi

  suffix=$ubuntu-$arch$identity_suffix
  image_tag=docker-ubuntu:$suffix
  container_name=docker-ubuntu-$suffix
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
      exec "${exec_command[@]}" "$container_id" /bin/zsh -l
      ;;
    status) show_status ;;
    remove) remove_container ;;
    remove-image) remove_image ;;
  esac
)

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
  colima:start | colima:stop | colima:restart | colima:status | colima:remove) ;;
  docker:build | docker:create | docker:start | docker:stop | docker:restart | docker:status | docker:remove | docker:remove-image | docker:ssh | docker:shell) ;;
  *) die "Unknown command for $target: $operation. See $target --help." ;;
esac

if (($# == 1)) && [[ $1 == -h || $1 == --help ]]; then
  if [[ $target == colima ]]; then colima_usage "$operation"; else docker_usage "$operation"; fi
elif [[ $target == colima ]]; then
  colima_main "$operation" "$@"
else
  docker_main "$operation" "$@"
fi
