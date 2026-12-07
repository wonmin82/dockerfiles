#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'HELP'
Usage: docker-env.sh [--context NAME] COMMAND [OPTIONS]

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

Environment options after COMMAND:
  --ubuntu VERSION      26.04 (default) or 24.04
  --platform PLATFORM   linux/arm64 or linux/amd64 (default: Engine native)
  --uid UID             Developer UID (default: 1000)
  --gid GID             Developer GID (default: 1000)

build:  --pull  --no-cache
create: --workspace PATH  --ssh-port PORT  --ssh-bind ADDRESS  --ssh-public-key PATH
ssh:    --identity-file PATH  --forward-agent

Default SSH bind: 127.0.0.1
Default SSH ports: 26.04 arm64 11022, 26.04 amd64 12022,
                   24.04 arm64 13022, 24.04 amd64 14022
Use -h or --help for help without contacting Docker.
HELP
}

die() {
  printf 'docker-env: %s\n' "$*" >&2
  exit 1
}

need_value() {
  (($# >= 2)) && [[ -n $2 && $2 != -* ]] || die "$1 requires a value."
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
  local ids record actual_platform managed actual_ubuntu actual_arch actual_uid actual_gid revision
  image_id=
  ids=$("${docker[@]}" image ls --no-trunc --quiet --filter "reference=$image_tag")
  [[ -n $ids ]] || return 0
  [[ $ids =~ ^sha256:[0-9a-f]{64}$ ]] || die "Unexpected image listing for $image_tag."
  record=$("${docker[@]}" image inspect --format "{{.Id}}|{{.Os}}/{{.Architecture}}|$label_fields" "$image_tag")
  IFS='|' read -r image_id actual_platform managed actual_ubuntu actual_arch actual_uid actual_gid revision <<<"$record"
  [[ $record != *$'\n'* && $ids == "$image_id" && $actual_platform == "$platform" &&
    $managed == true && $actual_ubuntu == "$ubuntu" && $actual_arch == "$arch" &&
    $actual_uid == "$uid" && $actual_gid == "$gid" && $revision =~ ^[0-9a-f]{40}$ ]] ||
    die "Refusing image tag $image_tag with mismatched identity or ownership."
}

get_container() {
  local ids record name hostname managed actual_ubuntu actual_arch actual_uid actual_gid revision
  local name_pattern=${container_name//./[.]}
  container_id=
  container_image=
  container_state=
  ids=$("${docker[@]}" container ls --all --no-trunc --quiet --filter "name=^/$name_pattern$")
  [[ -n $ids ]] || return 0
  [[ $ids =~ ^[0-9a-f]{64}$ ]] || die "Unexpected container listing for $container_name."
  record=$("${docker[@]}" container inspect \
    --format "{{.Name}}|{{.Config.Hostname}}|{{.Image}}|{{.State.Status}}|$label_fields" "$ids")
  IFS='|' read -r name hostname container_image container_state managed actual_ubuntu actual_arch actual_uid actual_gid revision <<<"$record"
  [[ $record != *$'\n'* && $name == "/$container_name" && $hostname == "$container_name" &&
    $container_image =~ ^sha256:[0-9a-f]{64}$ && -n $container_state &&
    $managed == true && $actual_ubuntu == "$ubuntu" && $actual_arch == "$arch" &&
    $actual_uid == "$uid" && $actual_gid == "$gid" && $revision =~ ^[0-9a-f]{40}$ ]] ||
    die "Refusing container $container_name with mismatched identity or ownership."
  container_id=$ids
}

require_container() {
  get_container
  [[ -n $container_id ]] || die "Container $container_name does not exist. Run create first."
}

require_running() {
  require_container
  [[ $container_state == running ]] || die "Container $container_name is $container_state. Run start first."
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
    --build-arg "UBUNTU_VERSION=$ubuntu" --build-arg "DEV_UID=$uid" \
    --build-arg "DEV_GID=$gid" --build-arg "DOTFILES_REVISION=$revision" "$repo_dir"
)

physical_directory() {
  # Preserve trailing newlines so the caller can reject them instead of mounting a different path.
  (CDPATH='' cd -P -- "$1" && pwd -P && printf '.')
}

workspace_path() {
  local path home
  [[ -d $workspace ]] || die "Workspace is not an existing directory: $workspace"
  path=$(physical_directory "$workspace") || die "Cannot resolve workspace: $workspace"
  home=$(physical_directory "${HOME:?HOME is required to validate a workspace}") ||
    die 'Cannot resolve HOME to validate the workspace.'
  path=${path%$'\n.'}
  home=${home%$'\n.'}
  [[ $path != / && $path != "$home" ]] || die 'The host root and entire HOME cannot be mounted.'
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
  "${docker[@]}" cp "$temp/key" "$created:/etc/ssh/authorized_keys/developer" ||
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
    -o UpdateHostKeys=no -o PreferredAuthentications=publickey -p "$target_port" -l developer)
  if [[ -n $identity ]]; then
    [[ -f $identity && -r $identity ]] || die "Cannot read SSH identity file: $identity"
    command+=(-i "$identity" -o IdentitiesOnly=yes)
  fi
  exec "${command[@]}" -- "$target"
}

show_status() {
  get_image
  get_container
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
  printf 'Removing %s deletes its writable layer: local source, Git repos, history, Atuin data, settings, packages, and runtimes.\n' \
    "$container_name" >&2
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

docker=(docker)
if [[ ${1:-} == --context ]]; then
  need_value "$@"
  docker+=(--context "$2")
  shift 2
fi
case ${1:-} in
  -h | --help | help)
    (($# == 1)) || die 'Help does not accept options.'
    usage
    exit 0
    ;;
  build | create | start | stop | restart | ssh | shell | status | remove | remove-image)
    operation=$1
    shift
    ;;
  '') die 'A command is required. See --help.' ;;
  *) die "Unknown command: $1. See --help." ;;
esac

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
build=("${docker[@]}" build)
while (($#)); do
  option=$1
  case $option in
    -h | --help)
      usage; exit 0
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
      build+=("$option")
      shift
      ;;
    *) die "Unknown option for $operation: $option" ;;
  esac
done

command -v docker >/dev/null || die 'Docker CLI is required.'
if [[ -z $platform ]]; then
  native=$("${docker[@]}" info --format '{{.Architecture}}') || die 'Cannot query the selected Docker Engine.'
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

suffix=$ubuntu-$arch
if [[ $uid != 1000 || $gid != 1000 ]]; then
  suffix+=-u$uid-g$gid
fi
image_tag=docker-ubuntu:$suffix
container_name=docker-ubuntu-$suffix
repo_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
label=io.github.wonmin82.dockerfiles
label_fields="{{index .Config.Labels \"$label.managed\"}}|{{index .Config.Labels \"$label.ubuntu\"}}"
label_fields+="|{{index .Config.Labels \"$label.architecture\"}}|{{index .Config.Labels \"$label.uid\"}}"
label_fields+="|{{index .Config.Labels \"$label.gid\"}}|{{index .Config.Labels \"$label.dotfiles-revision\"}}"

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
    exec_command=("${docker[@]}" container exec -i --user developer --workdir /home/developer)
    if [[ -t 0 && -t 1 ]]; then
      exec_command+=(-t)
    fi
    exec "${exec_command[@]}" "$container_id" /bin/zsh -l
    ;;
  status) show_status ;;
  remove) remove_container ;;
  remove-image) remove_image ;;
esac
