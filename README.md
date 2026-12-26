<p align="center">
  <img src="Resources/icon.png" width="128" height="128" alt="container-mcp icon: a shipping crate of three ribbed faces on a slate to steel blue square">
</p>

# container-mcp

A local [MCP](https://modelcontextprotocol.io) server, written in Swift, that lets Claude manage the Linux containers run by Apple's [`container`](https://github.com/apple/container) tool on a Mac, under a policy you write. Claude can list, run, start, stop, exec into, build and delete containers without a terminal, every call passes one policy layer the tools cannot skip, and each of its 23 tools is a permission switch in Claude.

The server talks to the container service through apple/container's own Swift client library (`ContainerAPIClient`), the code the `container` command itself uses. It runs no other program, except `/bin/launchctl` when it starts the service, exactly as `container system start` does. Unlike the other servers, it depends on Apple's container packages on purpose, and every one of them is pinned to an exact version.

Not affiliated with or endorsed by Apple Inc.

## Tools

The tool descriptions in the client are one sentence each; this table says more. Listings are paged with `limit` and `offset`, and the first lines of a result say what it left out. A tool that runs, starts, stops, executes in, builds or deletes needs `confirm: true`, and all but the service start need `expected_name`, the name the caller believes the object has: the present name is read first, and a different one changes nothing and is reported with both names. A call refused for a missing `confirm` says what the call would do, for the person to agree to. A build says when no `<Dockerfile>.dockerignore` was found, and an empty output log says to read the boot log with `boot`. Containers, volumes and networks are named by their ID, which is their name; an image by its reference, beside its digest.

| Tool | Effect | What it does |
|---|---|---|
| `container_status` | read | Checks whether the container service runs and whether this server's configuration loaded. Starts nothing. |
| `container_list` | read | Lists the containers of the container service. A container listed as protected in the extension settings shows only its name and status. |
| `container_inspect` | read | Reads the full description of one container from the container service. |
| `container_get_logs` | read | Reads the end of one container's output, or of its boot log. Only the last 20 MiB of a log can be read. |
| `container_get_stats` | read | Reads one snapshot of a running container. |
| `container_list_images` | read | Lists the local images. |
| `container_inspect_image` | read | Reads one local image from the container service. |
| `container_list_volumes` | read | Lists the named volumes. With `name`, one volume whole. |
| `container_list_networks` | read | Lists the container networks. With `name`, one network whole. |
| `container_get_disk_usage` | read | Reads the disk space that images, containers and volumes use. |
| `container_run` | run | Creates one Linux container, labelled as created by this server, and starts it in the background unless 'start' is false. It runs the image's code in its own virtual machine, and a mount marked writable lets that code change files of this Mac. It pulls the image first when it is not stored locally. It takes its default CPU and memory from the configuration. Published ports always bind 127.0.0.1, and a mount is read-only unless 'writable' is true. It has no TTY, stdin, privileged, capability, socket or SSH options. It gives up after the configured pull timeout (at most 170 seconds), which a large image may exceed. |
| `container_start` | run | Starts one stopped container in the background. It runs the container's stored image code again, with the mounts, ports and networks stored in it, so those are approved again against the present settings first. A container that is already running is left as it is. |
| `container_stop` | update | Stops one container gracefully, then kills it after 'timeout_seconds'. Its processes and tmpfs contents are lost; the files in mounts and volumes stay. |
| `container_run_command` | run | Runs an argument array, never a shell string, in one running container, with no TTY and no stdin. The command has the container's network and its writable mounts, so it can reach hosts on the internet and change files of this Mac that the container may write. It is killed at the timeout (the configured one, at most 170 seconds). |
| `container_pull_image` | create | Downloads one image from its registry into the local image store and unpacks it. The registry sees the image reference and this Mac's address. It stops at the configured pull timeout (at most 170 seconds), so an image that takes longer cannot be pulled. |
| `container_build_image` | run | Builds one image from a folder with BuildKit and tags it, replacing a tag this server built or pulled earlier. The Dockerfile's RUN steps run in the container tool's shared buildkit container, with network access, and its base images are downloaded from their registries. It starts that buildkit container, or deletes and recreates it when its settings differ. It stops at the configured build timeout (at most 170 seconds), so a build that takes longer cannot finish. |
| `container_create_volume` | create | Creates one named volume, labelled as created by this server. Its size is the only driver option. |
| `container_create_network` | create | Creates one container network, labelled as created by this server, with no plugin options and no IPv6 prefix. |
| `container_start_system` | update | Starts the container service when it is not running, by registering its launch agent with launchd as the container tool does; a service that is already running is left as it is. It never installs a kernel: when none is configured it says how to install one. It downloads the init image only from a listed registry. |
| `container_delete` | delete | Deletes one stopped container and its root filesystem. It cannot be undone. |
| `container_delete_image` | delete | Deletes one image reference. It cannot be undone. |
| `container_delete_volume` | delete | Deletes one volume and all its data. It cannot be undone. |
| `container_delete_network` | delete | Deletes one network. It cannot be undone. |

## What it can reach

This server runs outside the macOS App Sandbox. The reason was measured: every tool but one could run inside the sandbox with four groups of exceptions (an XPC lookup of the service, two folders under the home folder and read access to `/usr/local/`), but `container_start_system` registers the container service's launch agent with `launchctl bootstrap`, which the sandbox refuses (exit 5), and the exceptions would only fence the client: the service, not this process, performs the mounts. So what limits the process is the policy in code, below.

- It talks to the container service over XPC and writes the images it pulled or built to `~/Library/Application Support/container-mcp/state.json`, private to you.
- It reads the folders you list in the extension's settings and nothing else: a build context, a Dockerfile and its ignore file. The one exception is a Finder alias in a path it is given, which it reads to find the original. Mount folders are an exception to the rule that macOS decides what a server may reach, because no macOS control covers what a container may mount: the service performs the mount. The folders are checked after resolving symlinks and `..`.
- macOS asks for access to Desktop, Documents or Downloads the first time a build reads a context there. Mounts of those folders are asked for by the container service itself.
- It sends no Apple event and opens no app.

## Settings

The policy is set in the extension's settings: in the install dialog, and afterwards under Settings → Extensions → Apple container. The desktop app passes them to the server as launch arguments when it starts it. The server reads them once; no tool can change them.

Write tools stay off until you turn on **Allow write tools**. Until then, and whenever the values are invalid or the server is started without them, only the read tools work and `container_status` says why. Invalid settings keep the protected list when it can still be read; when it cannot, every container counts as protected. Unknown or missing options make the settings invalid, so a typo cannot silently drop a limit.

| Option | Meaning | Default |
|---|---|---|
| `write_tools_enabled` | Allow write tools | off |
| `read_only_folders` | Folders containers may mount, read-only, and builds may read. Resolved (symlinks, `..`) when the server starts; each must exist. | none |
| `writable_folders` | Folders under which a mount may be read-write when the call asks | none |
| `host_port_min`, `host_port_max` | Host ports a container may publish, always on 127.0.0.1 (1024–65535) | 8000–8999 |
| `registries` | Registry domains images may be pulled from. `docker.io`, `registry-1.docker.io` and `index.docker.io` count as one. | docker.io, ghcr.io |
| `default_cpus`, `max_cpus` | CPUs a container gets when the call names none, and the most it may ask for | 2, 4 |
| `default_memory_mib`, `max_memory_mib` | Memory, the same way (at least 200 MiB) | 1024, 4096 |
| `log_max_lines`, `log_max_bytes` | The most lines and bytes one page of a log returns. Whatever is set, at most 40000 apply. | 500, 65536 |
| `exec_timeout_seconds`, `exec_max_output_bytes` | Default and maximum time an exec may run before it is killed, and the most stdout plus stderr it returns. Whatever is set, at most 170 seconds and 40000 characters apply. | 60, 65536 |
| `pull_timeout_seconds`, `build_timeout_seconds` | Time after which a pull (or a run that has to pull) and a build are abandoned. Whatever is set, at most 170 seconds apply. | 600, 1800 |
| `protected_containers` | Containers no tool may touch: no start, stop, exec, delete, inspect, logs or stats. Listing shows only their name and status. Every other container may be managed. | none |

Folder lists arrive as one argument per folder; registries and protected containers are comma-separated text, so no entry can contain a comma. An option left unset arrives as its literal `${user_config.…}` placeholder and counts as empty.

Started by hand, the server takes the same values as `--option value…` groups (`--write-tools-enabled true --read-only-folders /Users/user/Code …`, every option listed in `ConfigurationArguments.options`; a list may also be one comma-separated argument). With no arguments it runs read-only.

## Log

Every call is logged to `~/Library/Logs/codes.eneko.mcp/container-mcp-<date>.jsonl`, one JSON object a line, readable by your account only and kept for 90 days. A line holds the time, the server and its version, the tool, its effect, the kind of object, the name and identifier of each container, image, volume or network it touched (names cut to 60 characters), how many there were, the outcome, the kind of error and the duration. A call that runs, deletes or sends is written once before it acts and once after. It never holds a command line, an environment or build-argument value, a log line, an output, a path or the value of any argument.

## Install

### Requirements

- macOS 15 or later on Apple silicon (networks other than `default` need macOS 26).
- `container` **1.7.1** installed from the official package, with its service running (`container system start`) and a default kernel installed.
- Swift 6.2 or later (Xcode 26 or later) to build.

The server is built against the exact `container` release it talks to, because the service's messages are Swift structures with no version negotiation. After upgrading `container`, change the pin in `Package.swift` and `NativeBackend.expectedServiceVersion` together and rebuild; `PinTests` and `scripts/pack.sh` fail when they disagree. Until then the server only answers `container_status`, which reports the mismatch.

### Build and install

Releases on GitHub carry the source only, so you build the package yourself. With Xcode or its command line tools installed, run `make mcpb` from the repository folder. It builds the release binary for Apple silicon, signs it, checks that it is not sandboxed, that the packages are pinned and that the tools are declared, and writes `dist/container-mcp.mcpb`. Open that file with Claude Desktop: double-click it, or choose Settings › Extensions › Advanced settings › Install Extension.

Building fetches the pinned packages when they are not cached. To keep permissions across rebuilds, sign with a certificate of your own: set `MCPB_SIGN_IDENTITY` to its name or its hash before running the script. An ad-hoc signature has no designated requirement, so macOS ties each permission to the hash of that one binary.

The icon in `Resources/icon.icon` is drawn for this server with Icon Composer, and `Resources/icon.png` is its render.

### Skills

The plugin in `plugin/` holds two skills that teach Claude to use the tools. Run `make plugin-zip` and upload `dist/container-skills.zip` in Customize → Plugins, or install `plugin/` in Claude Code with `claude plugin marketplace add .` and `claude plugin install container-mcp@container-mcp`. The plugin carries no server.

## Policy

Each limit is enforced in `Sources/ContainerMCPCore/Policy` and has unit tests in `Tests/ContainerMCPCoreTests` named after it. `scripts/check-limit-tests.swift` switches each limit off in turn and checks that a test then fails.

1. **The policy is yours.** It comes from the extension's settings, is read once at startup and is changed by no tool. Without it, or until you allow write tools, only read tools work.
2. **Mount allowlist.** A host path is resolved with `realpath(3)` (symlinks, `..`, letter case) before it is checked, must lie inside a mount root, and is mounted read-only unless that root is writable and the call asks. A Finder alias in the path of a mount or of a build context is first followed to its original, which the same rule then judges, and the result says so; an alias whose original is gone, protected or outside the roots is refused without naming it. Always refused, also when inside a root: any path that is, is inside, or contains the server's state or log folder, Claude Code's settings (`~/.claude`, and the real folder of its settings file when that is a link), `~/.ssh`, `~/Library`, the keychain folders, the container tool's data (`~/.config/container`, its application root, `/usr/local/libexec/container`); and the home folder itself and `/`. Volumes the server did not create cannot be mounted. `container_start` approves the stored mounts, volumes, published ports and networks of a stopped container again before it runs it, so a container made by another tool, or under an earlier policy, cannot start with more than the present policy allows.
3. **Loopback only.** Every published port binds 127.0.0.1; the input has no field for an address. Host ports must be in the configured range.
4. **Ownership.** Containers listed as protected cannot be touched by any tool: not started, stopped, exec'd into, deleted, inspected, read for logs or stats, and listing shows only their name and status. The list applies even while write tools are off. The container tool's own containers (labelled with a `com.apple.container` role or plugin, such as `buildkit`) can be read but never changed. Every other container may be managed; delete refuses running ones. Everything the server creates carries `container-mcp.managed-by=container-mcp`, and volumes, networks and images the server did not create (images: did not pull while absent, or build) cannot be deleted.
5. **No host environment.** Environment variables and build arguments only as `KEY=value`; the key-only form is refused. At startup the server also removes from its own process every environment variable except `HOME`, `USER`, `LOGNAME`, `TMPDIR` and a fixed `PATH`, so library code that reads the environment (`SSH_AUTH_SOCK`, `BUILDKIT_COLORS`) finds nothing to pass on.
6. **No shell.** Commands are argument arrays from the tool input to the service; a string is refused. Nothing is interpolated anywhere.
7. **Bounds.** A page of a log holds at most the configured lines and bytes, and earlier lines are read with `offset`. Exec has a timeout (the process is killed) and an output cap. Pull and build have timeouts and report MCP progress. Every run gets the default CPUs and memory and cannot exceed the maximums: a count, size or time that is outside its range is moved to the nearest allowed value and the result says which was used, while a port is refused.
8. **Images.** Pulls only from listed registries. A run whose image is not stored locally would pull it, so the same rule applies, also to the service's init image. A build context must be inside a mount root and the Dockerfile inside the context. The images a Dockerfile makes BuildKit fetch (`FROM`, `COPY --from`, `RUN --mount=from=`, `# syntax=`) must come from listed registries and may not be named through variables; every reading of the `# escape=` directive is checked, and `build_args` may not set `BUILDKIT_SYNTAX`. The ignore file (`<Dockerfile>.dockerignore`) must lie inside the context. A Dockerfile or ignore file that is a Finder alias is judged by its original. Aliases among the files of a context or of a mounted folder are not followed: the builder and the container get the alias file itself. A build may not take over the tag of an image the server did not create.
9. **Confirmation and names.** The tools that run, start, stop, exec, build, delete or start the service are refused without `confirm: true` before the service is read, and a name that differs from the present one changes nothing.
10. **Refusals** read `Refused by rule <rule>: <reason>. Allowed: <what would be>` and never include an environment or build-argument value.

## Development

```bash
make test
CONTAINER_MCP_INTEGRATION=1 make test
swift scripts/check-limit-tests.swift
swift build -c release
.build/release/container-mcp-probe .build/release/container-mcp <scratch folder> <policy options…>
```

The unit tests run against `FakeBackend`, which records every call that reaches it and changes its state as the service would. The integration test and the probe call the real container service and create only resources named `container-mcp-it-…` or `container-mcp-probe-…`, labelled as the server's, and delete them at the end. The integration test needs `docker.io/library/alpine:3.21` to be absent beforehand, so that deleting it afterwards is safe, and it starts the shared `buildkit` container, leaving it stopped if it was stopped. The probe passes the policy options to the server itself; its read-only and writable folders must be the scratch folder's `readonly` and `writable` subfolders. It also checks that progress only grows and that nothing arrives after a call's reply.

## Known limits

- **Run against the real container service:** nothing in this version. The unit tests use a fake backend; the integration test and the probe were not run, because they start containers, pull images and start the shared builder on this Mac. The native adapter in `Sources/ContainerMCPNative` was only built.
- **Run against the packed binary:** `initialize`, `tools/list`, a call with a wrong argument and a call without `confirm`, over stdin. No call reached the container service.
- **The stored configuration is checked at start, not while a container runs.** A container that was allowed when it started keeps running after the settings change.
- **Names equal identifiers.** A container, volume or network has no name apart from its ID, so `expected_name` repeats the identifier; it still stops a call that names one object and means another. An image is named by its reference, which `container_list_images` shows beside its digest.
- **Open network.** A container has the default network's access to the internet, so a read-only mount can still be read and sent out. Only the host ports are bound to 127.0.0.1.

## Licence

MIT. See `LICENSE`.
