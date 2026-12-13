#!/usr/bin/env bash
# Internal configuration handling for docker-env.sh.
# The CLI provides the parser state, resolved settings, and resource constants.
# shellcheck disable=SC2154

config_keys=(colima.cpus colima.memory colima.disk_min docker.context docker.ubuntu docker.platform
  docker.user docker.uid docker.gid docker.workspace docker.ssh_port docker.ssh_bind
  docker.ssh_public_key docker.identity_file docker.ca_cert)

config_error() {
  local location
  printf -v location '%q' "$config_file"
  if [[ -n ${line_number:-} ]]; then location+=:$line_number; fi
  die "$location: $*"
}

setting_error() {
  local LC_ALL=C
  case $1 in
    colima.*)
      # Keep GiB conversions exact within the JSON integer bound.
      if [[ ! $2 =~ ^[1-9][0-9]{0,6}$ ]] || (($2 > 8388607)); then
        printf 'expected a positive integer no greater than 8388607'
      fi
      ;;
    docker.context)
      if [[ ! $2 =~ ^[a-zA-Z0-9][a-zA-Z0-9_.+-]+$ ]]; then
        printf 'invalid Docker context name'
      fi
      ;;
    docker.ubuntu)
      if [[ $2 != 24.04 && $2 != 26.04 ]]; then printf 'expected Ubuntu 24.04 or 26.04'; fi
      ;;
    docker.platform)
      if [[ $2 != linux/arm64 && $2 != linux/amd64 ]]; then printf 'expected linux/arm64 or linux/amd64'; fi
      ;;
    docker.user)
      local reason
      if ! reason=$(bash "$repo_dir/scripts/setup.sh" validate-user "$2" 2>&1); then
        reason=${reason#setup: }
        printf '%s' "${reason:-username validation failed}"
      fi
      ;;
    docker.uid | docker.gid)
      valid_id "$2" || printf 'expected a nonzero decimal ID no greater than 4294967294'
      ;;
    docker.ssh_port)
      valid_port "$2" || printf 'expected a decimal port from 1 to 65535'
      ;;
    docker.ssh_bind)
      valid_bind "$2" || printf 'expected an unbracketed IPv4 or IPv6 address'
      ;;
  esac
}

validate_cli_setting() {
  local reason
  reason=$(setting_error "$1" "$3")
  [[ -z $reason ]] || die "$2: $reason"
}

config_path() {
  local path=$1 base=$2
  local shell_parameter='[$]([-a-zA-Z_?!#*@$]|[0-9]([^0-9]|$))'
  local single_quoting="(^|[/[:blank:]])'|'[^'/]*'($|[/[:blank:]])"
  case $path in
    *[[:cntrl:]]* | *'`'* | *'"'* | *\\* | *\$\(* | *\$\{* | *\$\[* | *\$\'*) return 1 ;;
  esac
  # Preserve embedded apostrophes and literal prices such as price$100.
  [[ ! $path =~ $shell_parameter && ! $path =~ $single_quoting ]] || return 1
  case $path in
    /*) ;;
    \~/*)
      [[ ${HOME:-} == /* ]] || return 1
      path=${HOME%/}/${path:2}
      ;;
    \~*) return 1 ;;
    *) path=${base%/}/$path ;;
  esac
  [[ $path != *[[:cntrl:]]* ]] || return 1
  printf '%s' "$path"
}

valid_ssh_identity_path() {
  [[ $1 != *[[:cntrl:]]* && $1 != *%* && $1 != *\$\{* ]]
}

config_read_bytes() {
  # od reads the original once. Reject bytes before Bash can discard NULs.
  # The final dot preserves trailing newlines in the command substitution.
  (od -An -v -t u1 <"$config_file") 2>/dev/null | LC_ALL=C awk '
    BEGIN { line = 1 }
    {
      for (i = 1; i <= NF; i++) {
        byte = $i + 0
        if ((cr && byte != 10) || (byte < 32 && byte != 9 && byte != 10 && byte != 13) ||
            byte == 127 || (previous == 194 && byte >= 128 && byte <= 159)) {
          bad = 1
          exit
        }
        if (byte != 13) printf "%c", byte
        if (byte == 10) line++
        cr = (byte == 13)
        previous = byte
      }
    }
    END {
      if (bad || cr) {
        printf "Invalid control byte at line %d.\n", line > "/dev/stderr"
        exit 1
      }
      printf "."
    }
  '
}

load_environment_config() {
  local input line key value index path reason escaped_key line_number='' found
  local LC_ALL=C
  config_file=
  config_selection='disabled by --no-config'
  config_values=()
  if [[ $no_config == true ]]; then
    [[ -z $config_path_arg ]] || die '--config and --no-config cannot be used together.'
    return
  fi

  if [[ -n $config_path_arg ]]; then
    # PATH is a literal CLI argument, with the invocation directory as its base.
    config_file=$config_path_arg
    if [[ $config_file != /* ]]; then config_file=${PWD%/}/$config_file; fi
  else
    config_file=$repo_dir/docker-env.conf
    if [[ ! -e $config_file && ! -L $config_file ]]; then
      # A false file test alone cannot distinguish absence from inaccessible entries.
      [[ -r $repo_dir && -x $repo_dir ]] || config_error 'cannot access configuration directory'
      found=$(find "$repo_dir/." ! -name . -prune -name docker-env.conf -print 2>/dev/null) ||
        config_error 'cannot inspect configuration directory'
      if [[ -z $found ]]; then
        config_file=
        config_selection='default file absent'
        return
      fi
    fi
  fi

  [[ -f $config_file && -r $config_file ]] || config_error 'expected a readable regular file or a symlink to one'
  input=$(config_read_bytes) || config_error 'cannot read and validate the complete configuration'
  line_number=0
  while IFS= read -r line; do
    ((line_number += 1))
    line=${line#"${line%%[![:blank:]]*}"}
    [[ -n $line && $line != '#'* ]] || continue
    [[ $line == *=* ]] || config_error 'expected key=value'
    key=${line%%=*}
    key=${key%"${key##*[![:blank:]]}"}
    value=${line#*=}
    value=${value#"${value%%[![:blank:]]*}"}
    value=${value%"${value##*[![:blank:]]}"}
    for index in "${!config_keys[@]}"; do
      [[ $key != "${config_keys[index]}" ]] || break
    done
    if [[ $key != "${config_keys[index]}" ]]; then
      printf -v escaped_key '%q' "$key"
      config_error "unknown key $escaped_key"
    fi
    [[ -z ${config_values[index]:-} ]] || config_error "$key: duplicate key"
    [[ -n $value ]] || config_error "$key: empty value"

    case $key in
      docker.workspace | docker.ssh_public_key | docker.identity_file | docker.ca_cert)
        path=$(config_path "$value" "${config_file%/*}") ||
          config_error "$key: unsupported path syntax"
        case $key in
          docker.workspace)
            [[ $path != *,* && $path != *'"'* ]] ||
              config_error "$key: workspace paths cannot contain commas or double quotes"
            ;;
          docker.identity_file)
            valid_ssh_identity_path "$path" ||
              config_error "$key: path contains OpenSSH expansion syntax"
            ;;
        esac
        value=$path
        ;;
      *)
        reason=$(setting_error "$key" "$value")
        [[ -z $reason ]] || config_error "$key: $reason"
        ;;
    esac
    config_values[index]=$value
  done <<<"${input%.}"
}

config_setting() {
  local index
  for index in "${!config_keys[@]}"; do
    if [[ $1 == "${config_keys[index]}" ]]; then
      printf '%s' "${config_values[index]:-}"
      return
    fi
  done
}

resolve_setting() {
  resolved_setting=$3
  if [[ $seen_options == *" $2 "* ]]; then
    return
  fi
  local value
  value=$(config_setting "$1")
  resolved_setting=${value:-$3}
}

show_config_file() {
  local LC_ALL=C
  if [[ -n $config_file ]]; then
    printf 'Configuration: %q\n' "$config_file"
  else
    printf 'Configuration: %s\n' "$config_selection"
  fi
}

show_setting() {
  local source=$5
  if [[ $seen_options == *" $2 "* ]]; then
    source=CLI
  elif [[ -n $(config_setting "$1") ]]; then
    source=config
  fi
  printf '%s: %s [%s]\n' "$3" "$4" "$source"
}

show_colima_config() {
  show_config_file
  printf 'Profile: %s [fixed]\nDocker context: %s [fixed]\n' "$colima_profile" "$colima_context"
  printf 'Required runtime: Docker with Kubernetes disabled [fixed]\n'
  show_setting colima.cpus --cpus 'Start CPU request' "${cpus:-existing/native default}" native
  local memory_display='existing/native default'
  if [[ -n $memory ]]; then memory_display="$memory GiB"; fi
  show_setting colima.memory --memory 'Start memory request' "$memory_display" native
  if [[ -n $disk ]]; then
    printf 'Start disk request: %s GiB exact [CLI]\n' "$disk"
  elif [[ -n $disk_min ]]; then
    printf 'Start disk request: %s GiB minimum [config]\n' "$disk_min"
  else
    printf 'Start disk request: preserve an existing disk, %s GiB for a new disk [default]\n' "$colima_default_disk"
  fi
}

show_docker_config() {
  local LC_ALL=C
  local workspace_display='none' public_key_display='automatic key discovery' identity_display='OpenSSH selection'
  local context_source=native
  if [[ -n $workspace ]]; then printf -v workspace_display '%q' "$workspace"; fi
  if [[ -n $public_key ]]; then printf -v public_key_display '%q' "$public_key"; fi
  if [[ -n $identity ]]; then printf -v identity_display '%q' "$identity"; fi
  if [[ $host_os == Darwin ]]; then context_source='macOS default'; fi

  show_config_file
  show_setting docker.context --context 'Docker context' "${context:-existing Docker CLI connection}" "$context_source"
  show_setting docker.ubuntu --ubuntu Ubuntu "$ubuntu" default
  show_setting docker.platform --platform Platform "${platform:-Engine native, unresolved}" native
  show_setting docker.user --user User "$username" default
  show_setting docker.uid --uid UID "$uid" default
  show_setting docker.gid --gid GID "$gid" default
  printf 'Home: %s [derived]\n' "$dev_home"
  if [[ -n $platform ]]; then
    printf 'Expected image: %s [derived]\nExpected container and hostname: %s [derived]\n' "$image_tag" "$container_name"
  else
    printf 'Expected image, container and hostname: unresolved until Engine platform is known\n'
  fi
  show_setting docker.workspace --workspace 'Create workspace' "$workspace_display" default
  local port_source=derived
  if [[ -z $ssh_port ]]; then port_source=unresolved; fi
  show_setting docker.ssh_port --ssh-port 'Create SSH port' "${ssh_port:-depends on Engine platform}" "$port_source"
  show_setting docker.ssh_bind --ssh-bind 'Create SSH bind' "$ssh_bind" default
  show_setting docker.ssh_public_key --ssh-public-key 'Create SSH public key' "$public_key_display" native
  show_setting docker.identity_file --identity-file 'SSH identity file' "$identity_display" native
  if [[ $seen_options == *' --no-ca-cert '* ]]; then
    printf 'Custom CA request: none [CLI]\n'
  else
    local ca_display=none
    if [[ -n $ca_cert ]]; then printf -v ca_display '%q' "$ca_cert"; fi
    show_setting docker.ca_cert --ca-cert 'Custom CA request' "$ca_display" default
  fi
  printf 'SSH agent forwarding: explicit --forward-agent only\n'
}

resolve_colima_config() {
  local resolved_setting
  resolve_setting colima.cpus --cpus "$cpus"
  cpus=$resolved_setting
  resolve_setting colima.memory --memory "$memory"
  memory=$resolved_setting
  if [[ -z $disk ]]; then disk_min=$(config_setting colima.disk_min); fi
}

resolve_docker_config() {
  local resolved_setting
  resolve_setting docker.context --context "$context"
  context=$resolved_setting
  resolve_setting docker.ubuntu --ubuntu "$ubuntu"
  ubuntu=$resolved_setting
  resolve_setting docker.platform --platform "$platform"
  platform=$resolved_setting
  resolve_setting docker.user --user "$username"
  username=$resolved_setting
  resolve_setting docker.uid --uid "$uid"
  uid=$resolved_setting
  resolve_setting docker.gid --gid "$gid"
  gid=$resolved_setting
  resolve_setting docker.workspace --workspace "$workspace"
  workspace=$resolved_setting
  resolve_setting docker.ssh_port --ssh-port "$ssh_port"
  ssh_port=$resolved_setting
  resolve_setting docker.ssh_bind --ssh-bind "$ssh_bind"
  ssh_bind=$resolved_setting
  resolve_setting docker.ssh_public_key --ssh-public-key "$public_key"
  public_key=$resolved_setting
  resolve_setting docker.identity_file --identity-file "$identity"
  identity=$resolved_setting
  if [[ $seen_options != *' --no-ca-cert '* ]]; then
    resolve_setting docker.ca_cert --ca-cert "$ca_cert"
    ca_cert=$resolved_setting
  fi
}
