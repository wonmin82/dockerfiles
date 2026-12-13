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

`create` copies one public key. It uses the path supplied by
`--ssh-public-key PATH` or `docker.ssh_public_key`. Without either setting it looks for `~/.ssh/id_ed25519.pub`,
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
Top-level, target, and command `--help` work without configuration or
management tools.

### Personal configuration

Copy the commented example and edit the settings you want to keep.

```bash
cp -n docker-env.conf.example docker-env.conf
./scripts/docker-env.sh colima config
./scripts/docker-env.sh docker config
```

The default file is `docker-env.conf` in the repository that contains the
script. It is selected from any invocation directory, and an absent default
file leaves the original defaults in effect. A fully commented copy of the
example also preserves those defaults. Use `--config PATH` after the command
to select a single alternate file, such as `ubuntu24.conf` or `amd64.conf`.
Each file is independent. Use `--no-config` to bypass file access. The two
options are mutually exclusive and each may appear at most once.

Root-level `.conf` files are ignored by Git. Files in other directories and
files already tracked by Git need separate protection. The build context
excludes personal configuration, the tracked example, and host-only CLI
scripts. Select files you trust and keep credentials out of them. The key
settings accept paths only. Save edits between invocations to avoid a
concurrent edit during a read.

Use one plain `key=value` assignment per line. The first `=` separates the
key and value. Surrounding spaces and tabs are trimmed. Spaces and further
equals signs inside a value are literal. Blank lines and whole-line comments
starting with `#`, including indented comments, are accepted. LF, CRLF and
a final line without a newline are supported. Values must be nonempty.
The CLI rejects duplicate or unknown keys, invalid values, disallowed control
bytes and incomplete reads. A selected file must be a readable regular file
or a symlink to one. Inline `#` characters are literal. Save changes manually
and remove a line or choose another file to unset a value.

The current working directory is the base for relative CLI file, workspace
and key paths. In the configuration file, relative paths use the directory
containing the selected file, including the directory of the symlink if
selected through one. Leading `~/` uses `HOME`. Write literal paths such as
`~/work/O'Brien/project`, `~/work/price$100`, or `my project=notes` directly.
The path grammar rejects shell quoting and escapes, parameter expressions
such as `$HOME` and `${HOME}`, other users' home expressions such as
`~otheruser`, and command substitutions such as `$(pwd)` and backticks.
Workspace paths cannot contain commas, double quotes, or control characters.
Identity paths also reject OpenSSH `%` tokens and `${...}` expansions.

Explicit CLI options take precedence over file values, even when the CLI
value equals a built-in default. File values take precedence over project
and native defaults. The CLI validates the entire file, including keys unused
by the command and values overridden by CLI options. It checks the final
Docker hostname before contacting the Engine. Workspace, SSH key, and
resource checks run only in commands that need them.

| Setting | Accepted value | Default when omitted |
| --- | --- | --- |
| `colima.cpus` | Positive vCPU count | Colima's native CPU setting |
| `colima.memory` | Positive integer GiB | Colima's native memory setting |
| `colima.disk_min` | Positive minimum data disk GiB | Preserve an existing disk, use 40 GiB for a new disk |
| `docker.context` | Docker context name | `colima-dockerfiles` on macOS, existing Docker CLI connection on Linux |
| `docker.ubuntu` | `26.04` or `24.04` | `26.04` |
| `docker.platform` | `linux/arm64` or `linux/amd64` | Selected Engine's native platform |
| `docker.user` | Valid development user and group name | `developer` |
| `docker.uid` | Decimal ID from 1 to 4294967294 | `1000` |
| `docker.gid` | Decimal ID from 1 to 4294967294 | `1000` |
| `docker.ca_cert` | Path to one PEM CA certificate or a PEM bundle | No custom CA |
| `docker.workspace` | Host directory path | No bind mount |
| `docker.ssh_port` | TCP port from 1 to 65535 | Derived from Ubuntu and platform |
| `docker.ssh_bind` | Unbracketed IPv4 or IPv6 address | `127.0.0.1` |
| `docker.ssh_public_key` | OpenSSH public-key file path | Automatic public-key discovery |
| `docker.identity_file` | Host SSH identity file path | OpenSSH selection |

The Colima resource limit is 8388607 for each setting. Resource requests
apply to `colima start`. The workspace, SSH port, bind address and public key
apply only to `docker create`. The identity path applies only to `docker ssh`.
The CA path selects a certificate for `docker build`.
`--pull`, `--no-cache`, `--data` and `--forward-agent` are CLI-only options
for their respective lifecycle commands.

For example, put the following in `ubuntu24.conf`.

```ini
docker.ubuntu=24.04
docker.platform=linux/arm64
docker.user=developer
```

```bash
./scripts/docker-env.sh docker config --config ubuntu24.conf
./scripts/docker-env.sh docker build --config ubuntu24.conf
./scripts/docker-env.sh docker create --config ubuntu24.conf
./scripts/docker-env.sh docker start --config ubuntu24.conf
./scripts/docker-env.sh docker ssh --config ubuntu24.conf
```

Multiple files can select different Docker environments on the same Engine
and share the one reserved Colima profile. Changing any selector chooses
an environment. For example, changing `--user` alone keeps the resolved UID
and GID and selects the corresponding image and container.

Use `config` to see resolved values, their sources, and expected names and
ports where determinable. Both config commands work on macOS and Linux
without Docker, Colima, Lima or jq. Engine-native architecture and the names
and port that depend on it remain unresolved until the Engine is queried.
Use `status` to see configuration alongside actual resources. If a file is
invalid, correct the reported entry or use `--no-config` to recover access.
With `--no-config`, supply explicit Docker selectors to reach an environment
that differs from the defaults.

### Docker commands

| Command | Behavior | Command-specific options |
| --- | --- | --- |
| `build` | Build or update the image tag | `--pull`, `--no-cache`, `--ca-cert PATH`, `--no-ca-cert` |
| `create` | Create a stopped container from the managed image and install its login key | `--workspace PATH`, `--ssh-port PORT`, `--ssh-bind ADDRESS`, `--ssh-public-key PATH` |
| `start` | Start the container, or succeed if it is running | |
| `stop` | Stop the container, or succeed if it is already stopped | |
| `restart` | Restart the container, or start it if stopped | |
| `ssh` | SSH to the published address of the running container | `--identity-file PATH`, `--forward-agent` |
| `shell` | Open a developer Zsh login shell via Docker exec | |
| `config` | Show resolved settings and expected targets offline | Creation options, `--identity-file PATH`, `--ca-cert PATH`, `--no-ca-cert` |
| `status` | Show settings and actual image, container, workspace, SSH port and build metadata | |
| `remove` | Delete the stopped managed container and its writable layer | |
| `remove-image` | Remove the managed image tag after checking for container references | |
| `help` | Print help without Docker | |

Put `--context NAME` after any Docker command. On macOS the default is
`colima-dockerfiles`, and an unavailable default Engine produces an error with
the Colima start command. On Linux the CLI uses the existing Docker connection
settings. A context from the selected file takes precedence over the OS
default. `--context` overrides both. When the CLI or file selects a context,
it takes precedence over `DOCKER_HOST` and `DOCKER_CONTEXT`. Builds use
the selected Engine's bundled builder.

```bash
./scripts/docker-env.sh docker build --context colima
./scripts/docker-env.sh docker status --context desktop-linux
```

Keep the same resolved selectors across commands for an environment.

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

### Custom CA certificates

On a network that requires a private CA, use a PEM file obtained from an
authority you trust. Keep it outside the checkout. A file can contain one
root or intermediate CA or multiple CA certificates. To assemble a bundle
from two PEM files with or without final newlines, use:

```bash
{ cat root-ca.crt; printf '\n'; cat intermediate-ca.crt; printf '\n'; } > company-ca.pem
./scripts/docker-env.sh docker build --ca-cert company-ca.pem
./scripts/docker-env.sh docker config --ca-cert company-ca.pem
```

To apply the same selection on subsequent builds, set it in your personal
configuration:

```ini
docker.ca_cert=~/certs/company-ca.pem
```

On `docker build` and `docker config`, `--ca-cert PATH` overrides the file
and `--no-ca-cert` selects no custom CA while retaining the other file
settings. Each option may appear once and the two are mutually exclusive.
`--no-config` skips the entire file, including any CA setting. You can combine
it with `--ca-cert`. Relative CLI paths use the invocation directory.
Relative configuration paths use the selected configuration file's directory
and leading `~/` uses `HOME`. The existing literal path grammar and full-file
validation apply.

The managed build requires a readable regular file or a symlink to one.
It checks a private snapshot of the file before contacting Docker. Each PEM
X.509 certificate needs Basic Constraints `CA:TRUE`, Certificate Sign when
Key Usage is present, and a current validity period. Intermediate CAs are
accepted without a complete chain. Empty files, expired or not-yet-valid
certificates, leaf certificates, malformed PEM, private keys, PKCS#12, DER,
and mixed non-certificate data cause the build to fail. OpenSSL or LibreSSL
and the standard validation utilities are required on the host only for
CA-enabled builds. A missing or unreadable CA file does not prevent
configuration inspection or management of existing resources.

The build sends the validated snapshot only as the BuildKit secret
`custom_ca`. Its raw SHA-256 is the `CUSTOM_CA_SHA256` build argument. The
registration layer checks the request and secret together, adds individual
CA files to Ubuntu trust, and verifies their fingerprints in the combined
public and private bundle. The digest first affects this layer, after
prerequisites and before LLVM. Identical file bytes can reuse the cache even
at a different path. Adding, changing or removing the CA selection changes
the registration layer and its downstream dependencies. A dotfiles-only
revision change can reuse the CA and SDK layers. Cache reuse depends on other
build inputs and available layers. `--pull` and `--no-cache` work as before.
The CLI checks the certificate dates on every CA-enabled build, including
when Docker can reuse the registration layer.

`docker config` shows the next build's requested path or `none` and its
source without connecting to Docker. `docker status` also shows CA build
metadata for the current image tag and each selected existing container.
Each resource reports a digest, explicit `none`, legacy/unknown metadata
(missing label), or invalid metadata. These fields record build-time state.
The current trust store may have changed since the image was built.

Replace the CA file and rebuild to renew it. Run
`./scripts/docker-env.sh docker build --no-ca-cert` for a one-time removal
from the new image, or remove the configuration key for subsequent builds.
Both operations reuse the existing image tag. A container keeps its original
image and trust configuration until you back up its data and explicitly
stop, remove, create and start it. Follow the
[container backup instructions](#optional-workspace-and-data) and reuse its
creation settings. Installed CA material can persist in old images,
containers, build caches, and exported or pushed images. Check your
organization's distribution policy before sharing an image and review those
resources separately when retiring a CA.

#### Tool and SDK trust

APT/aptitude, curl, Git, wget, Go, mise, Rustup and Cargo use system trust
through their Ubuntu or upstream TLS implementations. Atuin's native TLS
also uses the OpenSSL trust paths. The following variables are available
only for CA-enabled images in SDK and dotfiles provisioning, managed shells,
and both interactive and non-interactive SSH sessions. Child processes,
including new tmux servers, subshells and `mise exec`, inherit them. Attach
to a tmux server started with those settings or restart an older server
when changing its environment.

| Setting | Reason |
| --- | --- |
| `SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt` | Gives precompiled Python's OpenSSL and statically linked OpenSSL clients a stable trust path. uv and uvx honor the same complete bundle instead of their bundled Mozilla roots. |
| `REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt` | Lets Requests and pip's supported bundle override include the system CAs. |
| `NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt` | Adds the combined system bundle alongside Node.js's built-in trust for Node and npm. |

These settings preserve TLS and artifact verification. See the
[mise TLS FAQ](https://mise.jdx.dev/faq.html#how-does-mise-handle-tls-certificates),
[uv TLS documentation](https://docs.astral.sh/uv/concepts/authentication/certificates/),
[pip HTTPS certificates](https://pip.pypa.io/en/stable/topics/https-certificates/),
and [Node.js CA environment variable](https://nodejs.org/api/cli.html#node_extra_ca_certsfile).

Direct `docker exec` commands use the installed system CAs. To pass the
application-specific values as well, add the settings from the table as
`-e KEY=value` arguments before the container ID when targeting a
CA-enabled container. For example, add
`-e SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt` for an arbitrary uv
command. Managed `docker shell` reads the settings from the running
container, so its environment can differ from the image currently tagged.

#### Build boundaries

Host Git access to resolve the dotfiles revision, Dockerfile frontend
retrieval, base image pulls, the APT bootstrap and prerequisites all need
working trust independently. Registration changes trust inside the image
for subsequent steps only. Host trust, Docker Engine trust, and the Colima
VM are managed separately.

When using `docker build` directly, a CA-enabled request needs both
`--secret "id=custom_ca,src=/path/to/ca.pem"` and
`--build-arg "CUSTOM_CA_SHA256=<raw SHA-256>"`. The default argument
`none` requires the secret to be absent when the layer executes. Direct
builds skip the CLI's preflight. BuildKit excludes secret bytes from its
cache key, so a cache hit may skip secret presence, digest and expiry
checks. Use the managed CLI for per-request validation. See
[Docker's build cache rules](https://docs.docker.com/build/cache/invalidation/#build-secrets).

### Development account

The default account and primary group are both `developer`, with UID and
GID `1000`. The default home and working directory are `/home/developer`.
Set `--user` to choose the account and group together. Its home and working
directory become `/home/USERNAME`. The account uses a Zsh login shell and
passwordless sudo inside the container. The build determines the account.
Use the same resolved user, UID and GID on subsequent commands.

```bash
./scripts/docker-env.sh docker build --user developer
./scripts/docker-env.sh docker create --user developer --ssh-port 11023
./scripts/docker-env.sh docker start --user developer
./scripts/docker-env.sh docker ssh --user developer --forward-agent
./scripts/docker-env.sh docker shell --user developer
```

The name must match `^[a-z_][a-z0-9_-]{0,31}$` and avoid reserved Ubuntu system
account and group names. The image build checks the actual account, group,
UID, GID, and home directory for conflicts. It can safely reuse the recognized
Ubuntu base account at UID 1000.
An existing group name must match the requested GID and qualify for reuse.
If GID 1000 belongs to a retained Ubuntu account, use an available GID for a
different UID, such as `--user developer --uid 501 --gid 1001` when those IDs
are available.

For Ubuntu 26.04 ARM64, use `docker-ubuntu:SUFFIX` for the image and
`docker-ubuntu-SUFFIX` for both the container and its hostname.

| Username | UID:GID | Suffix |
| --- | --- | --- |
| `developer` | `1000:1000` | `26.04-arm64` |
| `developer` | `501:1000` | `26.04-arm64-u501-g1000` |

A custom account adds `-user-USERNAME-uUID-gGID` to the suffix.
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
| `restart` | Restart the existing VM using Colima's native saved settings | |
| `config` | Show resolved start requests offline | `--disk SIZE`, `--cpus COUNT`, `--memory SIZE` |
| `status` | Show start requests, VM allocation, disk capacity, runtime identity and Engine connectivity | |
| `remove` | Remove the stopped VM through Colima's interactive delete | `--data` |
| `help` | Show Colima help | |

The project reserves the `dockerfiles` profile and its `colima-dockerfiles`
Docker context. New VMs use the Docker runtime, the native architecture and
Colima's VM type default. CPU and memory use Colima's defaults when omitted.
A new data disk uses `--disk`, then `colima.disk_min`, then 40 GiB.
Colima sizes the separate VM system disk using its own default. Start options
accept positive integers, with memory and disk sizes in GiB. Kubernetes and context activation
are disabled. New VMs use Colima's built-in defaults in place of any shared
profile template. VM starts leave the user's SSH config and active Docker context
alone. The CLI operates on the reserved profile in Colima's configuration home,
including its standard `_lima` subdirectory. It refuses a `LIMA_HOME` pointing
elsewhere because the VM and the Docker socket could belong to different setups.

```bash
./scripts/docker-env.sh colima start --cpus 8 --memory 16 --disk 80
```

A running VM that satisfies the requested resources can stay running.
`start` leaves the VM unchanged and reports an error when an observed resource
fails a requirement or the CLI cannot verify it. Stop explicitly and
run `start` to apply changes. A stopped VM gets requested CPU and memory as
explicit native arguments, even if they match its last allocation. Unset
resources use native behavior. `restart` uses Colima's saved settings and
ignores the project's resource requests. Resource CLI flags are limited to
`start` and `config`.

`colima.disk_min` preserves a larger existing disk. `--disk` overrides the
minimum and requests an exact size. Existing disks can grow only, through
Colima's supported expansion path on a stopped VM. The CLI checks the actual
Lima runtime disk separately from the recorded Colima disk setting. A legacy
combined disk cannot satisfy a separate disk request. Remove that request
or use `--no-config` if it came from a file.

A retained disk must be reused at its current capacity first. For example,
to apply `colima.disk_min=80` to a retained 40 GiB disk, use the same
configuration selection throughout:

```bash
./scripts/docker-env.sh colima start --disk 40
./scripts/docker-env.sh colima stop
./scripts/docker-env.sh colima start
```

Before starting, the CLI checks that it can preserve the disk. After starting,
it verifies the original resource requests, preservation of the disk, the
Docker runtime with Kubernetes disabled, the dedicated socket, and Engine
reachability. On failure, inspect `colima status` for the known state.
The VM may still be running. Status shows VM-defined CPU and memory allocation,
the recorded disk setting when identifiable, and the actual capacity of the
separate runtime disk. The result next to each observation is `matched` for
an exact match, `satisfied` for a met disk minimum, `pending` for an unmet
request, `not requested` for an unset resource, or `unknown` when there is
insufficient information to compare. A retained disk's capacity can be
compared while it is detached. Lima disk attachment, live runtime identity,
and Engine connectivity are reported separately. Differences from the
configuration do not by themselves cause a status error.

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

The container publishes only SSH, using `127.0.0.1` by default. Before
creation with a non-loopback address, the CLI warns that the displayed bind
address and port may be accessible from other hosts. SSH uses the actual
published mapping of the running container. Docker initializes it with
`--init` and `unless-stopped`. The server allows public-key login for the
account configured at build time. Creation copies the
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
you trust. `--identity-file PATH` or `docker.identity_file` controls
authentication from the host and enables `IdentitiesOnly`. The identity
file stays on the host. The CLI copies only the login key's public record
at creation. Use a forwarded agent for Git SSH authentication and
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
Before deleting a container or image, the CLI shows the verified target,
Docker connection, selector sources, and data effects. Check `docker status`
with the same configuration selection and CLI overrides first. `remove`
also shows the actual workspace bind. Container-local data, including
installed packages and runtimes, is deleted. Files in the mounted host
workspace survive. `remove-image` verifies the tag and checks container
references before removal.

Changing creation settings leaves existing mounts, login keys and port
bindings in place. To apply them, back up and recreate the selected
container. To move to a different account, back up the old home, build and
create an environment with the new selectors, and restore the files needed
under the new account. Use the account's sudo access inside the container
to set ownership on restored files when needed.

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

The CLI tool layer uses GitHub's official Latest Release API for mise, uv, and
Atuin. It selects the exact stable GNU/Linux asset for AMD64 or ARM64 and
verifies its SHA-256 digest against the official release metadata before
installation in `/usr/local/bin`. Both `uv` and `uvx` come from the same archive.
Invalid release metadata, rate limits, download or verification failures,
and installation errors fail the build. Atuin login, import, and
synchronization remain explicit user actions.

### Language SDKs

The image installs [the SDK manifest](packages/mise.toml) as
`~/.config/mise/config.toml` for the selected development account. Ubuntu 24.04
and 26.04 on AMD64 and ARM64 use the same selectors. Resolved versions can
vary with build time and platform artifact availability.

The SDK layer selects the newest version eligible under mise's native
Stable/LTS and release-age rules. The current mise default can defer
selection of releases with known publication dates for 24 hours.
[mise minimum release age](https://mise.jdx.dev/security.html#minimum-release-age)

| SDK | Selector and included tools |
| --- | --- |
| Python | Latest stable ordinary CPython with a precompiled build for the platform. Includes `python`, `python3`, pip, venv, the standard library, and headers. mise verifies GitHub artifact attestations. Source builds, PyPy, and free-threaded builds are excluded from the default. |
| Rust | Latest numbered stable toolchain. The default profile provides `rustc`, Cargo, `rust-std`, `rustdoc`, docs, rustfmt, and Clippy. Adds `rust-analyzer`, `rust-src`, and `llvm-tools` for the native host target. Rustup and Cargo use `~/.rustup` and `~/.cargo`. The SDK uses its own LLVM tooling. Missing required components fail installation. |
| Go | Latest stable official Go SDK with `go`, `gofmt`, the standard library, and bundled tools. mise verifies SHA-256 and sets `GOROOT` and per-SDK `GOBIN` by default while dotfiles supply `GOPATH` and its usual PATH entries. `GOTOOLCHAIN=local` in the mise environment disables Go's automatic toolchain switching and downloads. |
| Node.js | mise's native `lts` alias selects the official precompiled Node.js binary with npm and npx. Corepack is available when bundled upstream. mise verifies the SHA-256 checksum and the OpenPGP signature on the checksum file. The alias can lag the official Active LTS transition. Source builds and extra global package managers are excluded. |

The baseline includes only the four SDKs and their bundled tools and libraries.

Ubuntu still provides `/usr/bin/python3`, `python3-dev`, and `python3-venv` for
system use. The activated environment selects the development Python. Variables
computed before activation can still refer to the system Python. uv and uvx
manage project dependencies and virtual environments, and uv can select its
own interpreter. These commands explicitly select the Python from mise.

```bash
uv venv --python "$(mise which python)" --no-python-downloads
UV_PYTHON="$(mise which python)" uv sync --no-python-downloads
```

Interactive Zsh uses the activation from dotfiles. Use `mise exec` for
non-interactive commands under the development account with its own home.

```bash
mise exec -- python --version
mise exec -- rustc --version
mise exec -- cargo --version
mise exec -- go version
mise exec -- node --version
mise exec -- npm --version
ssh developer@host 'mise exec -- python --version'
```

Project requests override image defaults per tool, with the nearest project
configuration taking precedence among project directories. Use `mise.toml`,
`.tool-versions`, or the SDK-specific files below. [Configuration hierarchy](https://mise.jdx.dev/configuration.html#configuration-hierarchy) · [Idiomatic version files](https://mise.jdx.dev/dev-tools/versions.html#idiomatic-version-files)

| SDK | Version files |
| --- | --- |
| Python | `.python-version`, `.python-versions` |
| Rust | `rust-toolchain.toml`, `rust-toolchain` |
| Go | `.go-version`, `go.mod`, `go.work`. mise uses a `toolchain goX.Y.Z` directive or an exact `go X.Y.Z` directive. An active workspace takes precedence over its modules. |
| Node.js | `.nvmrc`, `.node-version`, and `package.json` with a Node.js `devEngines.runtime` declaration. |

Inside a mise environment, `RUSTUP_TOOLCHAIN` selects the Rust toolchain ahead
of Rustup's own file lookup. Enabling the Rust version files lets mise pick up
the project's Rust request. Check the selection with
`mise exec -- rustup show active-toolchain`.

Startup, SSH login, shell activation, and directory changes leave SDK installs
and updates to the user. Run `mise install` explicitly for missing SDKs,
`mise use` to change a request, or `mise upgrade` to update installed versions
within the configured selectors. User changes, native installation state,
shims, and any mise lockfiles stay in the container.

Use these commands to check installed CLI and SDK versions and current SDK requests.

```bash
mise --version
uv --version
uvx --version
atuin --version
mise ls --installed
mise ls --current
```

### Download verification

Dynamic SHA-256 checks trust the official GitHub release metadata. They detect
a mismatch between the downloaded bytes and the published digest. If someone
substitutes both the artifact and its digest at the official source, the check
can still pass. An independently retained trusted hash would detect that
change.

On Linux, mise's native Rust backend downloads and runs the bootstrap script
from `https://sh.rustup.rs` over HTTPS. mise supplies no independent bootstrap
digest or signature check. After bootstrapping, Rustup performs its native
distribution checksum checks when installing the toolchain and components.
The build depends on the publishers' availability, asset naming, verification
data, and continued mise policy compatibility. [mise Rust backend](https://github.com/jdx/mise/blob/main/src/plugins/core/rust.rs)

### Dotfiles, build cache, and updates

Every `build` resolves the current [dotfiles main](https://github.com/wonmin82/dotfiles),
installs the verified commit, and records its SHA on the image. The Ubuntu
system installer runs as root. The Ubuntu user, Vim, and Zsh installers run
with the selected account's UID, GID, and home. The checkout stays at
`/opt/dotfiles`. Run `install-plugins && exec zsh` to initialize Antidote plugins.
The dotfiles SHA does not pin those plugin revisions. The standard build
can reuse earlier CLI and SDK layers when the dotfiles revision changes.
The SDK layer checks the effective mise policy, user-owned installation paths,
and required SDK executables, Python modules and headers, and Rust components.
The build compares the config's identity, path, contents, ownership and
permissions before and after dotfiles installation. It then rechecks the
mise policy and active SDKs.

Latest releases are resolved when the corresponding installation layers run.
An ordinary build may reuse versions already in the Docker cache. Use
`--no-cache` to rerun the layers and `--pull` to also check for a newer base.
Fresh layers log the architecture, selected CLI tags, assets, digests and
verification results, installed CLI and SDK versions, and mise policy checks.
A cache hit can reuse the results without replaying the install logs.

```bash
./scripts/docker-env.sh docker build
./scripts/docker-env.sh docker build --no-cache
./scripts/docker-env.sh docker build --pull --no-cache
```

A rebuilt tag leaves an existing container on its original image ID. After
backing up or pushing your work, replace the container to use the new image:

```bash
./scripts/docker-env.sh docker stop
./scripts/docker-env.sh docker remove
./scripts/docker-env.sh docker create
./scripts/docker-env.sh docker start
```

Select the original configuration or repeat the workspace, key and SSH port
options at recreation.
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
Use mise to add optional SDKs such as Ruby and Java. Other old opt-in
utilities, documentation generators, archive formats, VCS clients, and
specialist development libraries can be installed as needed. The old PPA and
third-party runtime repositories, Python 2, Mono/PHP bundles, GCC
non-C/C++/Fortran languages and multilib, tasksel, HSTR,
automatic dotfiles buildpkg, forced mirrors, and the /bin/sh override were
removed. Legacy images may contain credentials from their original build flow.

## Static verification and host preservation

Run `./tests/run.sh` with Bash, ShellCheck, shfmt, Hadolint, and actionlint
already available. It checks shell syntax, lint and formatting, the Dockerfile,
the Actions workflow, APT package manifests, and the presence of required
files, including the mise manifest.
It fails on missing tools and runs without network access, Docker, or code
changes. GitHub Actions prepares pinned validators on its ephemeral hosted
runner and invokes the same script for pull requests, main pushes, and manual
runs.

For repository implementation and validation, use existing host tools only.
Do not install, upgrade, or remove software, change host configuration, or
use a Colima VM operation, Docker build, image pull, or container run as a
verification workaround.
Run available static checks locally and use CI for the full suite. Static
checks leave the configuration commands, Colima lifecycle and resource
changes, Docker builds, dotfiles and SDK installers, and SSH sessions
unexercised. On all four Ubuntu and architecture combinations, actual
downloads and installation, SDK activation and runtime compatibility, Docker
cache behavior, image size, and setup time require separate runtime
verification.
