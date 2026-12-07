# SSH development workstation

Build a full Ubuntu workstation in Docker and work in it over SSH. The image
includes the GNU C, C++, and Fortran toolchains, Boost, LLVM, Git, Zsh, Vim,
tmux, and development documentation. Each Ubuntu and architecture pair has its
own image tag and container. Container data survives restarts.

## Requirements and supported targets

Use macOS or Linux with Bash 3.2 or later, Git, OpenSSH client tools, and a current
local Docker Engine with BuildKit. Start your Engine before using the CLI. On
Apple Silicon, Colima is the primary target. The CLI also uses the standard
Docker interfaces available on Docker Desktop and Linux. Select or start your
Docker environment using its own tools.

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

From this repository, run the following on the host.

```bash
./scripts/docker-env.sh build
./scripts/docker-env.sh create
./scripts/docker-env.sh start
./scripts/docker-env.sh ssh --forward-agent
```

`create` copies one public key. It first uses `--ssh-public-key PATH` if
specified, otherwise it looks for `~/.ssh/id_ed25519.pub`,
`~/.ssh/id_ecdsa.pub`, and `~/.ssh/id_rsa.pub`, in that order. Supply a
single OpenSSH public-key record. A present but invalid key is an error. Each
container generates its host keys on first start and keeps them across restarts.
Check its fingerprint before accepting the first connection.

`start` returns once Docker accepts startup. If SSH is unavailable, inspect
`docker logs CONTAINER` on the same Engine for initialization errors. Address
port conflicts at `create` or `start` by freeing the port or creating the
container with an explicit `--ssh-port`.

## Commands and options

```text
./scripts/docker-env.sh [--context NAME] COMMAND [OPTIONS]
```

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

Use `-h` or `--help` for help. Place `--context NAME` before the command.
Without it, the CLI uses Docker's configured connection. The CLI uses the
selected Engine's bundled builder and leaves global Docker settings intact.

Pass these selectors after every command for the same environment.

| Option | Values |
| --- | --- |
| `--ubuntu VERSION` | `26.04` or `24.04` |
| `--platform PLATFORM` | `linux/arm64` or `linux/amd64` |
| `--uid UID`, `--gid GID` | Nonzero developer IDs, both default to `1000` |

```bash
./scripts/docker-env.sh build --ubuntu 24.04
./scripts/docker-env.sh create --ubuntu 24.04
./scripts/docker-env.sh start --ubuntu 24.04
./scripts/docker-env.sh ssh --ubuntu 24.04

./scripts/docker-env.sh build --platform linux/amd64
./scripts/docker-env.sh create --platform linux/amd64
./scripts/docker-env.sh start --platform linux/amd64
./scripts/docker-env.sh ssh --platform linux/amd64
```

For Ubuntu 26.04 ARM64, the tag is `docker-ubuntu:26.04-arm64` and the
container and hostname are `docker-ubuntu-26.04-arm64`. Nondefault IDs add
`-uUID-gGID` to both. The CLI checks ownership labels and Docker IDs before
operating. Use one management command at a time for a given environment.
`remove` and `remove-image` succeed when their respective targets are absent.
The CLI surfaces Engine connection and permission errors.

## SSH and Git

The container publishes only SSH, using `127.0.0.1` by default. Docker
initializes it with `--init` and `unless-stopped`. The server allows a
public-key login only as `developer`. That account has passwordless sudo in
the container. Both SSH and `shell` start at `/home/developer`. SCP and SFTP
use the same SSH port and host-key checks.

To verify an SSH host-key prompt, use the same Docker Engine and trusted
container. For an ED25519 prompt on the default ARM64 environment:

```bash
docker exec docker-ubuntu-26.04-arm64 \
  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Compare the key type and SHA256 fingerprint shown by SSH with that output.
For another key type use the matching `ssh_host_*_key.pub` file. A recreated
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
./scripts/docker-env.sh create --workspace "$HOME/work/my-project"
```

This mounts that directory read/write at `/workspace` and leaves the login
directory at `/home/developer`. Docker needs access to the path. The CLI
resolves symlinks and rejects the root, the entire host home, and paths that
cannot safely be sent to `--mount`. It never creates or changes ownership of
the source directory.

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
local-only Git state, history, Atuin data, and settings. For example, on the
same Engine:

```bash
docker cp docker-ubuntu-26.04-arm64:/home/developer ./developer-backup
```

Record or export container-installed packages and runtimes separately as needed.
`remove` reports the actual workspace mount before deleting the stopped
container. Container-local data, including installed packages and runtimes, is
deleted. Files in the mounted host workspace survive. Changing bind mounts,
SSH keys, ports, or image revisions requires recreation.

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
system installer runs as root. Ubuntu user, Vim, and Zsh installers run as
developer. The checkout stays at `/opt/dotfiles`. Follow the upstream Zsh setup
with `install-plugins && exec zsh` when you want to initialize Antidote
plugins. The dotfiles SHA does not pin those plugin revisions.
The standard build reuses unchanged system layers. Force a fresh base and
package update when needed:

```bash
./scripts/docker-env.sh build
./scripts/docker-env.sh build --pull --no-cache
./scripts/docker-env.sh status
```

A rebuilt tag leaves an existing container on its original image ID. After
backing up or pushing your work, replace the container to use the new image:

```bash
./scripts/docker-env.sh stop
./scripts/docker-env.sh remove
./scripts/docker-env.sh create
./scripts/docker-env.sh start
```

Repeat any original workspace, key, or SSH port options at recreation.
Inspect disk usage and old image IDs with `docker system df` and
`docker image ls -a` on the same Engine. Use the CLI to remove an unused
managed tag. Review older untagged images separately before any manual removal.

```bash
./scripts/docker-env.sh remove-image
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
use a Docker build, image pull, or container run as a verification workaround.
Run available static checks locally and use CI for the full suite. Static
checks do not exercise image builds, dotfiles installers, or SSH sessions.
