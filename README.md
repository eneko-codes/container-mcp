# container-mcp

A local [MCP](https://modelcontextprotocol.io) server, written in Swift, that lets Claude
manage the Linux containers run by Apple's [`container`](https://github.com/apple/container)
tool on a Mac, under a fixed security policy the user writes. Claude can list, run, start,
stop, exec into, build and delete containers without a terminal, and every call passes one
policy layer that the tools cannot skip.

The server talks to the container service through apple/container's own Swift client
library (`ContainerAPIClient`), the code the `container` command itself uses. It runs no
other program, except `/bin/launchctl` when it starts the service, exactly as `container
system start` does.

## Tools

| Tool | What it does |
|---|---|
| `container_status` | Checks whether the container service runs and whether this server's configuration loaded. Without a valid configuration only the reading tools work. |
| `container_list` | Lists the containers. A container listed as protected in the extension settings shows only its name and status, and no tool may touch it. |
| `container_inspect` | Reads the full description of one container; 'fields' names the top-level members to return. |
| `container_get_logs` | Reads the end of one container's output, or of its boot log. Only the last 20 MiB of a log can be read. 'offset' is the number of lines to skip, counting back from the end of the log. |
| `container_get_stats` | Reads one snapshot of a running container. |
| `container_list_images` | Lists the local images. |
| `container_inspect_image` | Reads one local image; 'fields' names the top-level members to return. |
| `container_list_volumes` | Lists the named volumes. |
| `container_list_networks` | Lists the container networks. |
| `container_get_disk_usage` | Reads the disk space that images, containers and volumes use. |
| `container_run` | Creates one Linux container, labelled as created by this server, and starts it in the background unless 'start' is false. It takes its default CPU and memory from the configuration; 'cpus' and 'memory_mib' outside what the configuration allows are moved to the nearest allowed value, which the result names. Published ports always bind 127.0.0.1, and a mount is read-only unless 'writable' is true. It has no TTY, stdin, privileged, capability, socket or SSH options. It gives up after the configured pull timeout (at most 170 seconds), which a large image may exceed. |
| `container_start` | Starts one stopped container in the background. A container that is already running is left as it is. |
| `container_stop` | Stops one container gracefully, then kills it after 'timeout_seconds'. Its processes and tmpfs contents are lost; the files in mounts and volumes stay. |
| `container_exec` | Runs an argument array, never a shell string, in one running container, with no TTY and no stdin. It is killed at the timeout (the configured one, at most 170 seconds). |
| `container_pull_image` | Pulls one image and reports progress. It stops at the configured pull timeout (at most 170 seconds), so an image that takes longer cannot be pulled. |
| `container_build_image` | Builds one image from a folder with BuildKit and tags it, reporting progress. It uses the container tool's shared buildkit container, which it may start, or delete and recreate when its settings differ. It stops at the configured build timeout (at most 170 seconds), so a build that takes longer cannot finish. |
| `container_create_volume` | Creates one named volume, labelled as created by this server. Its size is the only driver option. |
| `container_create_network` | Creates one container network, labelled as created by this server, with no plugin options and no IPv6 prefix. |
| `container_start_system` | Starts the container service when it is not running; a service that is already running is left as it is. It never installs a kernel: when none is configured it says how to install one. It pulls the init image only from a listed registry. |
| `container_delete` | Deletes one stopped container and its root filesystem. It cannot be undone. |
| `container_delete_image` | Deletes one image reference. It cannot be undone. |
| `container_delete_volume` | Deletes one volume and all its data. It cannot be undone. |
| `container_delete_network` | Deletes one network. |

## Install

### Requirements

- macOS 15 or later on Apple silicon (networks other than `default` need macOS 26).
- `container` **1.7.1** installed from the official package, with its service running
  (`container system start`) and a default kernel installed.
- Swift 6.2 or later (Xcode 26 or later) to build.

The server is built against the exact `container` release it talks to, because the
service's messages are Swift structures with no version negotiation. After upgrading
`container`, change the pin in `Package.swift` and `NativeBackend.expectedServiceVersion`
together and rebuild. Until then the server only answers `container_status`, which reports the
mismatch.

### Build and install

Releases on GitHub carry the source only, with no package, so you build the package yourself. With Xcode or its command line tools installed, run `make mcpb` from the repository folder. It builds the release binary for Apple silicon, signs it and writes `dist/container-mcp.mcpb`. Then open `dist/container-mcp.mcpb` with Claude Desktop: double-click it, or choose Settings › Extensions › Advanced settings › Install Extension.

### Signing

The Swift build leaves a signature made by the linker. macOS treats a binary signed that way as signed by nobody and never shows it a permission dialog, so the packaging script always signs the binary again.

Unless told otherwise, it signs ad hoc: a signature with no certificate behind it. That is enough for macOS to run the server and to ask for the permissions it needs. But an ad-hoc signature carries no designated requirement, so macOS ties each permission to the hash of that one binary and asks again after every rebuild.

To keep permissions across rebuilds, sign with a certificate of your own: set `MCPB_SIGN_IDENTITY` to its name or its hash before running `make mcpb`. Moving from ad hoc to a certificate, or from one certificate to another, costs one fresh round of permission dialogs.

### Set up

#### Skills

Run `make plugin-zip` and upload `dist/container-mcp-skills.zip` in Customize → Plugins, or
install `plugin/` in Claude Code with `claude plugin marketplace add .` and
`claude plugin install container-mcp@container-mcp`.

#### Configuration

The policy is set in the extension's settings: in the install dialog, and afterwards under
Settings → Extensions → Apple container. The desktop app passes them to the server as
launch arguments when it starts it. The server reads them once; no tool can change them.

Write tools stay off until you turn on **Allow write tools**. Until then, and whenever the
values are invalid or the server is started without them, only the read tools work and
`container_status` says why. Invalid settings keep the protected list when it can still be
read; when it cannot, every container counts as protected. Unknown or missing options make
the settings invalid, so a typo cannot silently drop a limit.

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

Folder lists arrive as one argument per folder; registries and protected containers are
comma-separated text, so no entry can contain a comma. An option left unset arrives as its
literal `${user_config.…}` placeholder and counts as empty.

Started by hand, the server takes the same values as `--option value…` groups
(`--write-tools-enabled true --read-only-folders /Users/user/Code …`, every option listed in
`ConfigurationArguments.options`; a list may also be one comma-separated argument). With no
arguments it runs read-only.

Files the server writes, all private to you:

| File | Contents |
|---|---|
| `~/Library/Logs/container-mcp/audit.jsonl` | The audit log, one JSON line per call |
| `~/Library/Application Support/container-mcp/state.json` | The images the server pulled or built, which are the only ones it may delete |

## Known limits

Each limit is enforced in `Sources/ContainerMCPCore/Policy` and has unit tests in
`Tests/ContainerMCPCoreTests` named after it. `Scripts/check-limit-tests.swift` switches each
limit off in turn and checks that a test then fails.

1. **The policy is yours.** It comes from the extension's settings, is read once at startup
   and is changed by no tool. Without it, or until you allow write tools, only read tools
   work.
2. **Mount allowlist.** A host path is resolved with `realpath(3)` (symlinks, `..`, letter
   case) before it is checked, must lie inside a mount root, and is mounted read-only unless
   that root is writable and the call asks. Always refused, also when inside a root: any path
   that is, is inside, or contains the server's state or audit folder, Claude Code's
   settings (`~/.claude`, and the real folder of its settings file when that is a link),
   `~/.ssh`, `~/Library`, the keychain folders, the container tool's data (`~/.config/container`, its
   application root, `/usr/local/libexec/container`); and the home folder itself and `/`.
   Volumes the server did not create cannot be mounted.
3. **Loopback only.** Every published port binds 127.0.0.1; the input has no field for an
   address. Host ports must be in the configured range.
4. **Ownership.** Containers listed as protected cannot be touched by any tool: not
   started, stopped, exec'd into, deleted, inspected, read for logs or stats, and listing shows
   only their name and status. The list applies even while write tools are off. The container
   tool's own containers (labelled with a `com.apple.container` role or plugin, such as
   `buildkit`) can be read but never changed. Every other container may be managed; delete
   refuses running ones. Everything the server creates carries
   `container-mcp.managed-by=container-mcp`, and volumes, networks and images the server did
   not create (images: did not pull while absent, or build) cannot be deleted.
5. **No host environment.** Environment variables and build arguments only as `KEY=value`;
   the key-only form is refused. At startup the server also removes from its own process
   every environment variable except `HOME`, `USER`, `LOGNAME`, `TMPDIR` and a fixed `PATH`,
   so library code that reads the environment (`SSH_AUTH_SOCK`, `BUILDKIT_COLORS`) finds
   nothing to pass on.
6. **No shell.** Commands are argument arrays from the tool input to the service; a string
   is refused. Nothing is interpolated anywhere.
7. **Bounds.** A page of a log holds at most the configured lines and bytes, and earlier
   lines are read with `offset`. Exec has a timeout (the process is killed) and an output
   cap. Pull and build have timeouts and report MCP progress. Every run gets the default CPUs
   and memory and cannot exceed the maximums: a count, size or time that is outside its range
   is moved to the nearest allowed value and the result says which was used, while a port is
   refused. Every setting that bounds a result or a time is held to what the tool standard
   allows (below).
8. **Images.** Pulls only from listed registries. A run whose image is not stored locally
   would pull it, so the same rule applies, also to the service's init image. A build
   context must be inside a mount root and the Dockerfile inside the context. The images a
   Dockerfile makes BuildKit fetch (`FROM`, `COPY --from`, `RUN --mount=from=`, `# syntax=`)
   must come from listed registries and may not be named through variables; every reading of
   the `# escape=` directive is checked, and `build_args` may not set `BUILDKIT_SYNTAX`. The
   ignore file (`<Dockerfile>.dockerignore`) must lie inside the context. A build may not
   take over the tag of an image the server did not create.
9. **Audit log.** One JSON line per call, refusals and failures included: time, tool,
   arguments with environment and build-argument values redacted, decision, the rule that
   decided, and a short result. The file is created `0600` in a `0700` folder and opened
   with `O_APPEND`. Its folder can never be mounted.
10. **Refusals** read `Refused by rule <rule>: <reason>. Allowed: <what would be>` and never
    include an environment or build-argument value.

## Development

```bash
make test                                        # unit tests, fake backend
CONTAINER_MCP_INTEGRATION=1 make test            # plus the live test against the real service
swift Scripts/check-limit-tests.swift            # every limit has a test that catches its removal
swift build -c release                           # builds the server and the probe
.build/release/container-mcp-probe .build/release/container-mcp <scratch folder> <policy options…>
```

The integration test and the probe create only resources named `container-mcp-it-…` or
`container-mcp-probe-…`, labelled as the server's, and delete them at the end. The
integration test needs `docker.io/library/alpine:3.21` to be absent beforehand, so that
deleting it afterwards is safe, and it starts the shared `buildkit` container, leaving it
stopped if it was stopped. The probe passes the policy options to the server itself; its read-only
and writable folders must be the scratch folder's `readonly` and `writable` subfolders. It also
checks that progress only grows and that nothing arrives after a call's reply.

The MCP protocol is not a package dependency. **`Sources/ContainerMCPCore/Protocol/MCPServer.swift`,
`Protocol/Value.swift`, `Protocol/ToolStandard.swift` and the tests `MCPProtocolTests.swift` and
`ToolStandardTests.swift` are copied unchanged into every one of the owner's MCP servers** (the test
files differ only in their `@testable import`). `ToolStandard.swift` holds the limits and the fixed
wording of every notice that says what a result left out, and the guard `MCPServer.swift` passes every
result through; a tool bounds its own result, and the guard only catches the one that forgot.
A change to one is made to every copy in the same piece of work; never let a copy drift. What is
particular to this server, the protocol writer on its own file descriptor and the progress
notifications, is in `Sources/ContainerMCPCore/Server/ContainerMCPServer.swift`. The other
dependencies are apple/container and the libraries its client needs, all pinned exactly.

## Licence

MIT. See `LICENSE`.
