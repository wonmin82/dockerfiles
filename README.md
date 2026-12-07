# SSH development workstation

Build a full Ubuntu workstation in Docker and work in it over SSH. The image
includes the GNU C, C++, and Fortran toolchains, Boost, LLVM, Git, Zsh, Vim,
tmux, and development documentation. Each Ubuntu and architecture pair has its
own image tag and container. Container data survives restarts.

## Requirements and supported targets

Use macOS or Linux with Bash 3.2 or later, Git, OpenSSH client tools, and a current
local Docker Engine with BuildKit. On macOS, the default Engine is the dedicated
Colima profile. Colima management requires Docker CLI, jq, and Colima 0.9.0
or later with a compatible Lima CLI. The checks follow Colima 0.9.x and
0.10.x and use structured Colima profile and status output, Lima disk JSON,
and Lima disk resize support when expanding a disk. A different release needs
to provide the same interfaces and storage semantics. On Linux, start your
Docker Engine with your usual tools. Docker Desktop and other local Engines can
be selected with an explicit context.

| Ubuntu | `linux/arm64` SSH port | `linux/amd64` SSH port |
| --- | ---: | ---: |
| 26.04 LTS (Resolute, default) | 11022 | 12022 |
| 24.04 LTS (Noble) | 13022 | 14022 |

The default is the selected Engine's native architecture. An explicit foreign
platform requires emulation or other support already configured on that Engine.
These are implementation targets. CI verifies source statically. Image builds,
package co-installability, SSH login, and behavior on individual platforms
require runtime verification. Remote Engines, WSL2-specific integration, Podman,
and GPU integration are outside the supported scope.

## Quick start

On macOS, start the dedicated VM, then create your development container.

```bash
./scripts/docker-env.sh colima start
./scripts/docker-env.sh docker build
./scripts/docker-env.sh docker create
./scripts/docker-env.sh docker start
./scripts/docker-env.sh docker ssh --forward-agent
```

On Linux, with Docker already running:

```bash
./scripts/docker-env.sh docker build
./scripts/docker-env.sh docker create
./scripts/docker-env.sh docker start
./scripts/docker-env.sh docker ssh
```

`create` copies one public key. It first uses `--ssh-public-key PATH` if
specified, otherwise it looks for `~/.ssh/id_ed25519.pub`,
`~/.ssh/id_ecdsa.pub`, and `~/.ssh/id_rsa.pub`, in that order. Supply a
single OpenSSH public-key record. A present but invalid key is an error. Each
container generates its host keys on first start and keeps them across restarts.
Check its fingerprint before accepting the first connection.

`start` returns once Docker accepts startup. If SSH is unavailable, inspect
`docker --context colima-dockerfiles logs CONTAINER` on macOS,
or `docker logs CONTAINER` on the selected Engine for initialization errors. Address
port conflicts at `create` or `start` by freeing the port or creating the
container with an explicit `--ssh-port`.

## Commands and options

```text
./scripts/docker-env.sh <target> <command> [options]
```

Use the `colima` target for the VM and the `docker` target for the development
image and container. When migrating from the previous CLI, add `docker` before
the command and place `--context` after it. Pass each option at most once.
Top-level, target, and command `--help` work without Docker or Colima.

### Docker commands

| Command | Behavior | Command-specific options |
| --- | --- | --- |
| `build` | Build or update the image tag | `--pull`, `--no-cache` |
| `create` | Create a stopped container from the managed image and install its login key | `--workspace PATH`, `--ssh-port PORT`, `--ssh-bind ADDRESS`, `--ssh-public-key PATH` |
| `start` | Start the container, or succeed if it is running | |
| `stop` | Stop the container, or succeed if it is already stopped | |
| `restart` | Restart the container, or start it if stopped | |
| `ssh` | SSH to the published address of the running container | `--identity-file PATH`, `--forward-agent` |
| `shell` | Open a developer Zsh login shell via Docker exec | |
| `status` | Show the image and container state, including a tag/image mismatch | |
| `remove` | Delete the stopped managed container and its writable layer | |
| `remove-image` | Remove the managed image tag after checking for container references | |
| `help` | Print help without Docker | |

Put `--context NAME` after any Docker command. On macOS the default is
`colima-dockerfiles`, and an unavailable default Engine produces an error with
the Colima start command. On Linux the CLI uses the existing Docker connection
settings. An explicit context takes precedence on either OS, including over
`DOCKER_HOST` and `DOCKER_CONTEXT`. The CLI uses the selected Engine's bundled
builder in the requested build process.

```bash
./scripts/docker-env.sh docker build --context colima
./scripts/docker-env.sh docker status --context desktop-linux
```

Pass these selectors after every command for the same environment.

| Option | Values |
| --- | --- |
| `--ubuntu VERSION` | `26.04` or `24.04` |
| `--platform PLATFORM` | `linux/arm64` or `linux/amd64` |
| `--user USERNAME` | Development account and primary group name, default `developer` |
| `--uid UID`, `--gid GID` | Nonzero developer IDs, both default to `1000` |

```bash
./scripts/docker-env.sh docker build --ubuntu 24.04
./scripts/docker-env.sh docker create --ubuntu 24.04
./scripts/docker-env.sh docker start --ubuntu 24.04
./scripts/docker-env.sh docker ssh --ubuntu 24.04

./scripts/docker-env.sh docker build --platform linux/amd64
./scripts/docker-env.sh docker create --platform linux/amd64
./scripts/docker-env.sh docker start --platform linux/amd64
./scripts/docker-env.sh docker ssh --platform linux/amd64
```

### Development account

The default account and primary group are both `developer`, with UID and
GID `1000`. The default home and working directory are `/home/developer`.
Set `--user` to choose the account and group together. Its home and working
directory become `/home/USERNAME`. The account uses a Zsh login shell and
passwordless sudo inside the container. The build determines the account.
Pass the same `--user`, `--uid`, and `--gid` options on subsequent commands.

```bash
./scripts/docker-env.sh docker build --user wonmin82
./scripts/docker-env.sh docker create --user wonmin82 --ssh-port 11023
./scripts/docker-env.sh docker start --user wonmin82
./scripts/docker-env.sh docker ssh --user wonmin82 --forward-agent
./scripts/docker-env.sh docker shell --user wonmin82
```

The CLI uses the defaults unless you pass different values. To request the
host login name explicitly, run `./scripts/docker-env.sh docker build --user "$(id -un)"`.
The name must match `^[a-z_][a-z0-9_-]{0,31}$` and avoid reserved Ubuntu system
account and group names. The image build checks the actual account, group,
UID, GID, and home directory for conflicts. It can safely reuse the recognized
Ubuntu base account at UID 1000, including when you request `--user ubuntu`.
An existing group name must match the requested GID and qualify for reuse.
If GID 1000 belongs to a retained Ubuntu account, use an available GID for a
different UID, such as `--user wonmin82 --uid 501 --gid 1001` when those IDs
are available.

For Ubuntu 26.04 ARM64, use `docker-ubuntu:SUFFIX` for the image and
`docker-ubuntu-SUFFIX` for both the container and its hostname.

| Username | UID:GID | Suffix |
| --- | --- | --- |
| `developer` | `1000:1000` | `26.04-arm64` |
| `developer` | `501:1000` | `26.04-arm64-u501-g1000` |
| `wonmin82` | `1000:1000` | `26.04-arm64-user-wonmin82-u1000-g1000` |
| `wonmin82` | `501:1000` | `26.04-arm64-user-wonmin82-u501-g1000` |

The complete hostname must fit the Linux 64-byte limit. Shorten the username
or use shorter IDs if a combination exceeds it. SSH ports keep their existing
Ubuntu and architecture defaults. For environments of the same Ubuntu release
and architecture that run concurrently, set a distinct `--ssh-port` at creation.
The CLI reads the actual mapping when connecting. [Linux hostname limit](https://man7.org/linux/man-pages/man2/sethostname.2.html)

The CLI checks ownership labels and Docker IDs before operating, including
the exact `io.github.wonmin82.dockerfiles.user` label on the image and container.
Use one management command at a time for a given environment.
`remove` and `remove-image` succeed when their respective targets are absent.
The CLI surfaces Engine connection and permission errors.

### Colima commands

| Command | Behavior | Options |
| --- | --- | --- |
| `start` | Create the reserved VM or start the existing one | `--disk SIZE`, `--cpus COUNT`, `--memory SIZE` |
| `stop` | Stop the VM and its Docker Engine | |
| `restart` | Restart the existing VM with its saved resources | |
| `status` | Show the profile, VM state, runtime, architecture, resources, context, runtime disk, and Engine connectivity when running | |
| `remove` | Remove the stopped VM through Colima's interactive delete | `--data` |
| `help` | Show Colima help | |

The project reserves the `dockerfiles` profile and its `colima-dockerfiles`
Docker context. New VMs use the Docker runtime, the native architecture, Colima's
CPU, memory and VM type defaults, and a 40 GiB Docker data disk. Colima sizes
the separate VM system disk using its own default. Start options accept positive
integers, with memory and disk sizes in GiB. Kubernetes and context activation
are disabled. New VMs use Colima's built-in defaults in place of any shared
profile template. VM starts leave the user's SSH config and active Docker context
alone. The CLI operates on the reserved profile in Colima's configuration home,
including its standard `_lima` subdirectory. It refuses a `LIMA_HOME` pointing
elsewhere because the VM and the Docker socket could belong to different setups.

```bash
./scripts/docker-env.sh colima start --cpus 8 --memory 16 --disk 80
```

Starting a stopped existing VM uses its saved settings for omitted options.
Starting a running VM without resource options leaves the VM running in place.
Every successful start or restart verifies that the reserved profile is running
with Docker and Kubernetes disabled, the dedicated context points to its socket,
and the Docker Engine responds. If the Engine is unavailable, inspect
`./scripts/docker-env.sh colima status` before deciding whether to restart.
Stop the VM before changing resources. For an existing separate data disk, capacity
can only grow. The CLI checks Lima's actual capacity and confirms that the new
capacity was applied. Existing VMs with the older combined system and Docker
disk layout do not support disk resizing through this CLI. A VM recreated from
a retained disk uses that disk's current capacity. Start it before requesting an
expansion, then stop it and specify the new capacity.

For daily use on macOS, start the VM and container deliberately and connect.

```bash
./scripts/docker-env.sh colima start
./scripts/docker-env.sh docker start
./scripts/docker-env.sh docker ssh --forward-agent
```

To shut down:

```bash
./scripts/docker-env.sh docker stop
./scripts/docker-env.sh colima stop
```

Stopping Colima also stops any other containers using that VM's Docker Engine.
Before stopping a running VM, including during restart, the CLI checks the saved
runtime and uses Colima's live status to verify Docker, disabled Kubernetes, and the
dedicated socket. An Engine outage still allows an explicit stop or restart
when those checks and the context guards pass. If the live identity differs
or cannot be confirmed, the CLI leaves the VM running. Inspect
`colima --profile dockerfiles status --json` and follow the recovery guidance
below before using native lifecycle commands.

Colima removes the profile's context at shutdown and recreates it on startup.
If that context is active, select another context yourself before stopping,
restarting, or removing the VM. Other profiles and Docker Engines have
independent lifecycles.

Before removing the VM, stop it. Ordinary `colima remove` lets Colima remove
the VM and its profile directory. The CLI checks that both are gone and reports
any separate Docker runtime disk that remains. That disk can carry images,
containers, volumes, and other Docker data into a new VM for the same profile.
An older combined-disk profile can lose Docker data on ordinary VM removal.
Use `colima status` to see whether a separate disk is present.
[Colima data persistence](https://colima.run/docs/configuration/#data-persistence)

For complete removal:

```bash
./scripts/docker-env.sh colima stop
./scripts/docker-env.sh colima remove --data
```

Colima prompts before deletion. Images, containers, volumes, build cache,
container-local source, settings, and other development data in that VM can be
lost. The same command can delete a verified Docker disk retained by an earlier
VM removal. It checks that the VM, profile directory, and runtime disk are gone
before returning success. A declined or incomplete deletion returns an error
when any requested target remains. Check existing workspace locations before
removal and back up anything under Colima's configuration or VM storage.

#### Recovering an interrupted Colima start

First run `./scripts/docker-env.sh colima status`. It reports whether the VM
exists, whether a detached profile directory remains, and whether Lima can read
the runtime disk. The running VM state and Engine connectivity appear separately.
For more detail, use the native read-only listings below. Substitute the effective
Colima home for `/path/to/colima-home`. Colima uses an existing `COLIMA_HOME`
first, then an existing `~/.colima`, then `$XDG_CONFIG_HOME/colima` if set,
and otherwise `~/.colima`.

```bash
env -u COLIMA_PROFILE colima list --json
LIMA_HOME="/path/to/colima-home/_lima" limactl disk list --json colima-dockerfiles
```

- **No VM, disk, or saved configuration.** Run `./scripts/docker-env.sh colima start`
  again. A verified retained Docker disk with no saved configuration can also
  be reused by this command at its current capacity.
- **Only saved configuration remains.** Review and back up
  `dockerfiles/colima.yaml` under the Colima home. Confirm the Docker runtime and
  intended resources before resuming with the native command below. These Colima
  releases have no read-only command to validate a saved profile without a VM
  and may fall back to defaults if they cannot load the file. To discard a
  configuration containing only the owned, regular Docker profile YAML, use
  `./scripts/docker-env.sh colima remove` and review Colima's prompts. If native
  deletion cannot clear the file, and you have verified there is no VM or disk,
  move the saved configuration to a backup location before starting fresh.
- **Saved configuration and a verified retained disk.** Back up the configuration
  and use ordinary `colima remove` to discard the verified profile YAML while
  preserving the disk. Then run `colima start` through the management CLI to
  reuse that disk. Specify any previous CPU or memory overrides again if needed.
- **Incomplete disk, unknown VM state, or unfamiliar files.** Leave the data
  in place until you can identify it and back it up. Colima can format an
  unmarked disk during start and skip that disk during `delete --data`.
  If the Lima listing identifies a detached, dedicated disk and you explicitly
  intend to discard it, Lima's native `limactl disk delete colima-dockerfiles`
  can remove it using the same `LIMA_HOME`. If Lima cannot read the disk or
  ownership is uncertain, use upstream recovery guidance before taking any
  destructive action. Recheck with `./scripts/docker-env.sh colima status`
  before using the management CLI again.

To resume a reviewed configuration-only profile after confirming there is no
runtime disk, use the same Colima home and preserve the existing context and
SSH configuration. After native start, use the management CLI to verify the
Engine connection.

```bash
env -u COLIMA_PROFILE -u COLIMA_SAVE_CONFIG -u DOCKER_CONTEXT -u DOCKER_HOST \
  colima --profile dockerfiles start --activate=false --ssh-config=false \
  --kubernetes=false --template=false
./scripts/docker-env.sh colima start
```

[Colima start implementation](https://github.com/abiosoft/colima/blob/v0.10.3/cmd/start.go)
[Colima delete implementation](https://github.com/abiosoft/colima/blob/v0.10.3/app/app.go)
[Lima disk listing reference](https://lima-vm.io/docs/reference/limactl_disk_list/)

## SSH and Git

The container publishes only SSH, using `127.0.0.1` by default. Docker
initializes it with `--init` and `unless-stopped`. The server allows public-key
login only for the account configured at build time. Creation copies the
login key to `/etc/ssh/authorized_keys/USERNAME`. SSH and `shell` verify the
account and start at its home directory. SCP and SFTP use the same SSH port
and host-key checks.

To verify an SSH host-key prompt, use the same Docker Engine and trusted
container. For an ED25519 prompt on the default ARM64 environment:

```bash
docker --context colima-dockerfiles exec docker-ubuntu-26.04-arm64 \
  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Compare the key type and SHA256 fingerprint shown by SSH with that output.
On Linux, use your selected Docker connection settings. For another key type use the matching `ssh_host_*_key.pub` file. A recreated
container has new keys. Verify its fingerprint over Docker before removing
the old host entry with `ssh-keygen -R '[127.0.0.1]:11022'`. Use the actual
connected address and port for other environments. Verify the new fingerprint
again when reconnecting. The CLI bypasses host SSH config, disables connection
multiplexing, and retains standard known-hosts verification.

Agent forwarding is off by default. Pass `--forward-agent` to expose an
already running host agent to that SSH session. Enable it only for a container
you trust. `--identity-file PATH` controls authentication from the host
and enables `IdentitiesOnly`. The CLI copies only the login key's public
record at creation. Use a forwarded agent for Git SSH authentication and
configure your commit name, email, and signing preferences separately inside
the container.

A new SSH connection gets a new `SSH_AUTH_SOCK`. If an existing tmux pane
still points at the old socket, attach tmux from a fresh agent-forwarded
connection and open a new pane. To update the current shell from the
reattached session environment:

```bash
agent_env=$(tmux show-environment SSH_AUTH_SOCK)
if [[ $agent_env == SSH_AUTH_SOCK=* ]]; then
  export "$agent_env"
fi
```

## Optional workspace and data

By default the container has no host bind mount. To share a project, create
the container with an existing host directory.

```bash
./scripts/docker-env.sh docker create --workspace "$HOME/work/my-project"
```

This mounts that directory read/write at `/workspace` and leaves the login
directory at `/home/USERNAME`. Docker needs access to the path. The CLI
resolves symlinks and rejects the root, the entire host home, and paths that
cannot safely be sent to `--mount`. For the dedicated Colima context on macOS,
it also rejects the effective Colima configuration home and any directory
inside it, including paths reached through symlinks. Choose a project directory
outside that storage. The CLI never creates or changes ownership of the source
directory.

On Colima, check that the directory is available in the VM and writable from
the container. Compare host ownership with `id` inside the container. For
example, build with `--uid 501 --gid 1001` and use those same flags on subsequent
commands when those IDs suit your mount. The UID and GID must be available in
the image or match the recognized Ubuntu default account/group where safe.
UID 1000 can reuse and rename the default `ubuntu` account. If that account
retains GID 1000, use an unused GID for a different developer UID. On Docker
Desktop, also check file sharing for the chosen path. The effective ownership
seen by Docker depends on the host and VM sharing configuration.

Back up the container before removing it. Git push protects commits and refs
you actually push. Use `docker cp` for untracked and uncommitted source,
local-only Git state, history, Atuin data, and settings. For example, with the
default account and dedicated Colima context on macOS:

```bash
docker --context colima-dockerfiles cp docker-ubuntu-26.04-arm64:/home/developer ./developer-backup
```

Record or export container-installed packages and runtimes separately as needed.
`remove` reports the actual workspace mount before deleting the stopped
container. Container-local data, including installed packages and runtimes, is
deleted. Files in the mounted host workspace survive. Changing bind mounts,
SSH keys, ports, accounts, or image revisions requires recreation. To move
to a different username, back up the old home, build and create the new
environment with its selectors, and restore the files needed under the new
account. Use the account's sudo access inside the container to set ownership
on restored files when needed.

For resources from older builds that lack the user label, verify the old
image tag and container ID with Docker on the same Engine. Back up the data
before using Docker directly to stop and remove the old container and clear
the old tag. Rebuild and create the environment with the updated CLI.

## Packages, dotfiles, and updates

The image uses Ubuntu APT for Git and common packages, with separate download
and install operations. Bootstrap uses apt-get only to install aptitude.
The build runs Ubuntu's unminimize before the development install and preserves
system man pages, locales, and LLVM documentation/examples. Aptitude installs
common and LLVM packages together with recommends, rejects plans that remove
packages, checks installed packages, and clears APT caches for each layer.
It permits additional downloads during installation.

[LLVM's official APT repository](https://apt.llvm.org/) provides the stable
LLVM 23 Fullset. The build verifies the signing-key fingerprint, uses an HTTPS
Deb822 source scoped with Signed-By, pins the named LLVM packages to that
origin, and verifies the selected candidate and installed version. The 36
direct packages are published for Noble and Resolute on both architectures.
The original list included `libllvm-23-ocaml-dev`. The
[LLVM packaging team removed it](https://tracker.debian.org/news/1814036/accepted-llvm-toolchain-23-12314-1-source-into-unstable/).
The manifest follows the published set with that approved adjustment.
Common LLVM commands have unversioned links in `/usr/local/bin`. The distro
continues to manage `cc`, `c++`, and `ld`.

The image verifies architecture-specific GitHub Release SHA-256 digests for
[mise 2026.12.5](https://github.com/jdx/mise/releases/tag/v2026.12.5),
[uv 0.13.13](https://github.com/astral-sh/uv/releases/tag/0.13.13), and
[Atuin 18.26.0](https://github.com/atuinsh/atuin/releases/tag/v18.26.0) before
installing them in `/usr/local/bin`. uv includes `uvx`. Use mise to manage
additional language runtimes and uv with the provided system Python. Atuin
setup and history remain in the container. Login, import, and synchronization
are user actions.

Every `build` resolves the current [dotfiles main](https://github.com/wonmin82/dotfiles),
installs the verified commit, and records its SHA on the image. The Ubuntu
system installer runs as root. The Ubuntu user, Vim, and Zsh installers run
with the selected account's UID, GID, and home. The checkout stays at
`/opt/dotfiles`. Run `install-plugins && exec zsh` to initialize Antidote plugins.
The dotfiles SHA does not pin those plugin revisions. The standard build
reuses unchanged system and tool installation layers when the account changes.
Force a fresh base and package update when needed:

```bash
./scripts/docker-env.sh docker build
./scripts/docker-env.sh docker build --pull --no-cache
./scripts/docker-env.sh docker status
```

A rebuilt tag leaves an existing container on its original image ID. After
backing up or pushing your work, replace the container to use the new image:

```bash
./scripts/docker-env.sh docker stop
./scripts/docker-env.sh docker remove
./scripts/docker-env.sh docker create
./scripts/docker-env.sh docker start
```

Repeat any original workspace, key, or SSH port options at recreation.
Inspect disk usage and old image IDs with `docker system df` and
`docker image ls -a` on the same Engine. Use the CLI to remove an unused
managed tag. Review older untagged images separately before any manual removal.

```bash
./scripts/docker-env.sh docker remove-image
```

### Legacy package changes

The four Ubuntu-specific images and their setup scripts are replaced by the
same package manifests on both LTS releases. Aptitude, unminimize, SSH,
automatic restart, GCC/G++, Fortran, Boost and Boost documentation, LLVM,
man pages, Vim documentation, Zsh, tmux, CMake/Ninja, Autotools, GDB, cscope,
Git docs/email, Doxygen/Graphviz, and common diagnostics remain. Universal
Ctags replaces Exuberant Ctags, ripgrep replaces ack, Python 3 and uv replace
the older Python and virtualenv stacks, and Atuin covers interactive history.
Use mise for language SDKs previously installed in bulk, including Node.js,
Go, Ruby, Java, and Rust. Other old opt-in utilities, documentation generators,
archive formats, VCS clients, and specialist development libraries can be
installed as needed. The old PPA and third-party runtime repositories, Python 2,
Mono/PHP bundles, GCC non-C/C++/Fortran languages and multilib, tasksel, HSTR,
automatic dotfiles buildpkg, forced mirrors, and the /bin/sh override were
removed. Legacy images may contain credentials from their original build flow.

## Static verification and host preservation

Run `./tests/run.sh` with Bash, ShellCheck, shfmt, Hadolint, and actionlint
already available. It checks shell syntax, lint and formatting, the Dockerfile,
the Actions workflow, package manifests, and the presence of required files.
It fails on missing tools and runs without network access, Docker, or code
changes. GitHub Actions prepares pinned validators on its ephemeral hosted
runner and invokes the same script for pull requests, main pushes, and manual
runs.

For repository implementation and validation, use existing host tools only.
Do not install, upgrade, or remove software, change host configuration, or
use a Colima VM operation, Docker build, image pull, or container run as a
verification workaround.
Run available static checks locally and use CI for the full suite. Static
checks do not exercise Colima VM lifecycle or resource changes, Docker image
builds, dotfiles installers, or SSH sessions.
