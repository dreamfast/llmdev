# llmdev

llmdev is a Docker image and a launcher script that bundle an AI coding sandbox, with pi, Go, PHP, Python, QEMU, chromium and more inside. It's linux/amd64 only.

I built it so an AI coding agent gets a whole toolchain in one sandbox, and every path back to my host is a deliberate choice.

## Requirements

- Docker with BuildKit.
- bash 4.4 or newer.
- A Linux host.

## Quick start

1. Clone the repo. The steps below assume it lands at `~/src/llmdev`.
2. From your project directory, run `~/src/llmdev/llmdev --writeconfig`. That writes a `.llmdev` there with every option off.
3. Run `~/src/llmdev/llmdev` from the same directory. With no image yet it builds one first, then pi starts.

The launcher finds its Dockerfile, `.env` and `VERSION` next to itself, so a symlink or an alias to it works from any directory.

The first build takes a while and downloads a lot. QEMU, chromium, five PHP versions, Go and Node are all in there.

## Everyday commands

| Command | What it does |
|---|---|
| `./llmdev --rebuild` | Rebuilds the image, reusing cached layers, then starts pi as usual. |
| `./llmdev --no-cache` | Rebuilds with every step run again, then starts pi. Implies `--rebuild`. |
| `./llmdev --shell` | Starts a bash shell in the container instead of pi, with the same mounts. |
| `./llmdev --dry-run` | Prints the parsed options and the full `docker run` arguments. Starts nothing and needs no daemon. |
| `./llmdev --info` | Shows the launcher and image versions, the project config, the build flags and every installed tool. |
| `./llmdev --version` | Shows the launcher version from the `VERSION` file, the image's own version and its build date. Warns when the image is stale against the tree. |
| `./llmdev --help` | Shows the full help text. |

## Running pi from anywhere

1. Add one line to `~/.bashrc`:

   ```bash
   alias pi='/home/maxx/scripts/opencode-docker/llmdev --pi'
   ```

2. Run `source ~/.bashrc`, or open a new shell.

`pi` now starts pi in the current directory from anywhere, using that project's `.llmdev`.

- Launcher flags go before pi's own arguments. `pi --shell` gives a bash shell in the sandbox and `pi --dry-run` prints the docker command.
- Anything the launcher doesn't recognise is passed through to pi inside the container.
- The `--pi` is deliberate. It keeps the alias from shadowing a `pi` installed on the host, and inside the container `pi` on `PATH` is still the real binary. The alias only affects the host shell.

## Keeping tools current

A tool with no pin resolves to its newest release whenever its build step runs.

`--rebuild` may reuse cached layers, so a step that hasn't changed doesn't run and its tools stay put. `--no-cache` is the real update-everything command.

To pin a tool, set `TOOL_VERSION=` in `.env`, `GO_VERSION=1.23.4` for example. An absent or empty pin takes the newest release.

The base image stays behind. The launcher never pulls, so `--no-cache` reuses the `debian:bookworm-slim` already on the host.

Run `docker pull debian:bookworm-slim` to move it too.

pi itself can move without a rebuild. `./llmdev --help` has the line.

## Build configuration

The build reads `.env` from the launcher's own directory, the one holding the Dockerfile. Copy `.env.example` to `.env` to start.

The file is gitignored and never enters the build context. Its values reach `docker build` as `--build-arg` flags.

Every `BUILD_*` key defaults to `true`. Set one to `false`, in lower case and nothing else, to leave that group out of the image.

The keys by group:

- Emulation: `BUILD_QEMU`, `BUILD_LIBVIRT`
- Browser: `BUILD_CHROMIUM`
- Languages: `BUILD_PHP`, `BUILD_GO`, `BUILD_PYTHON`, `BUILD_NODE_EXTRAS`
- Database clients: `BUILD_DBS`
- Single-binary tools: `BUILD_DOCKER_CLI`, `BUILD_HUGO`, `BUILD_JIRA_CLI`, `BUILD_GITEA_MCP`, `BUILD_IMAGEMAGICK`
- Build toolchain: `BUILD_BUILD_TOOLS`
- Network diagnostics: `BUILD_NET_TOOLS`
- X11 clipboard: `BUILD_X11`
- GitHub CLI: `BUILD_GH`
- Agent: `BUILD_PI`

`.env.example` has the full list with a comment on each key. Trust it over this page if the two ever disagree.

The image version comes from the `VERSION` file. An `LLMDEV_VERSION` line in `.env` changes nothing.

Some tools take a `*_VERSION` pin in the same file, and the `Version pins` section of `.env.example` lists them.

## Runtime configuration

Runtime options live in `.llmdev` in each project directory. `./llmdev --writeconfig` writes one with everything off and never overwrites an existing file.

The file is per machine, so keep it out of git. This repo's `.gitignore` covers its own copy, and your projects need their own rule or a global excludes file.

A flag turns on with `true` and any other value is off. `gpu` is the one exception, since any value it gets is the GPU spec.

A project with no `.llmdev` runs with every option off.

| Key | Meaning |
|---|---|
| `gnupg=true` | Mounts `~/.gnupg` read-only. The entrypoint copies it inside the container for gpg, so the host keyring is never written. |
| `gh=true` | Mounts `~/.config/gh` read-only. `gh` reads its token from there, so it never appears on a command line. |
| `jira=true` | Mounts `~/.config/.jira` and `~/.netrc` read-only, when they exist. |
| `ssh=true` | Mounts `~/.ssh` read-only. |
| `docker=true` | Mounts `/var/run/docker.sock` and adds its group. Inside the container, `docker` talks to the host daemon. |
| `kvm=true` | Passes `/dev/kvm` and adds its group, so QEMU gets hardware acceleration. |
| `fuse=true` | Passes `/dev/fuse` and adds `SYS_ADMIN`, so FUSE mounts such as nbdfuse work. Can't combine with `docker=true`. |
| `x11=true` | Passes the X socket for clipboard image paste in pi. Needs an image built with `BUILD_X11`. |
| `gpu=true` | Passes every GPU to the container. Any other value, `0` or `device=GPU-uuid`, goes to `--gpus` as written and needs the nvidia runtime on the host. |
| `env=false` | Masks `.env`, `.env.local` and `.env.production` in the project root behind a placeholder, so the agent can't read their secrets. `true` shows them. |
| `intelephense=true` | Mounts `~/intelephense` read-only, for the Intelephense PHP language server. |
| `readonly=true` | Makes the root filesystem immutable, with tmpfs on `/tmp`, `/var/tmp` and `/run`. Caches and history still write, they live in the volumes. |
| `dns=1.1.1.1` | A DNS server for the container. Ignored with `network=host`. |
| `network=bridge` | `bridge` gives the container its own network stack, with `host.docker.internal` reaching the host. `host` shares the host's stack. |
| `mem=2g` | A memory limit in the form `docker --memory` takes. A leaking process gets OOM-killed inside the container instead of eating the host. |
| `mounts=/srv/data,/opt/tools:ro` | Absolute host paths, mounted at the same path inside the container. A `:ro` suffix mounts one read-only, and repeat the line to add more. |

A few keys also take a one-off override from the environment, `LLMDEV_NETWORK=host ./llmdev` for one. The comments in `llmdev` list them all.

## Volumes

Three named volumes hold what should outlive a container. Each name ends in the uid that ran the launcher, `llmdev-home-1000` for uid 1000, so two accounts on one host never share a home.

- `llmdev-home-<uid>` sits at `/home/user`. Dotfiles, `/home/user/opt`, `/home/user/work` and whatever else lands in the home tree.
- `llmdev-local-<uid>` sits at `/home/user/.local`. Tools installed with `npm install -g` or `pip install --user`, plus shell history and the composer and cargo homes.
- `llmdev-cache-<uid>` sits at `/home/user/.local/cache`. Tool caches for npm, pip, uv, go and composer, safe to delete at any time.

Reset one with `docker volume rm llmdev-cache-$(id -u)`, swapping in `llmdev-home-$(id -u)` or `llmdev-local-$(id -u)` for the others.

A volume keeps what it was first given. Files a later image adds under `/home/user` don't reach an existing home volume.

## Security

The default posture is closed.

- The container runs as your own uid and gid.
- Every capability is dropped and `no-new-privileges` is set.
- `--init` reaps zombies and a PID limit of 4096 caps forks.
- The container gets its own network stack, and `.env` files in the project root are masked.
- From your home, only `~/.pi` read-write and `~/.gitconfig` read-only are mounted, plus the project directory wherever it lives.

Every opt-in is a door, and this is what each one opens.

- `docker=true` is root on the host. Anything that can reach the socket can start a privileged container.
- `fuse=true` adds `SYS_ADMIN` and drops `no-new-privileges`. That is close to host root, the same access `docker=true` gives, so the launcher refuses the pair.
- `x11=true` lets container processes read the clipboard and inject input into the X session.
- `gpu=true` passes the GPU and its driver into the container.
- `kvm=true` passes a device, `/dev/kvm`.
- `network=host` shares the host's network stack.
- `mounts=` binds whatever host paths you name.
- `gnupg`, `gh`, `jira`, `ssh` and `intelephense` bind host directories read-only. Read-only blocks writes and leaves reads open, so the agent can read everything in them, keys and tokens included.
- `readonly=true` works the other way. It makes the root filesystem immutable, which takes access away.

All of that is fine on a machine you own. On a shared host it isn't.

## `~/.pi`

`~/.pi` on the host is mounted at `/home/user/.pi` read-write, and that is on purpose. pi updates its own extensions and rewrites its config at runtime, so a read-only mount would break both.

So the agent shares your real pi setup and can change it.

## Image ownership

The build bakes in the uid and gid of whoever runs it, so `/home/user` in the image and the volumes line up with that account.

A different account on the same host should run `./llmdev --rebuild` before its first launch. It then gets its own volumes, named with its uid.

## Architecture

linux/amd64 only. Node, Go, Jira, Hugo and Gitea MCP all download x86_64 binaries, so the build stops with an error on any other architecture.

## Licence

MIT. See the `LICENSE` file.
