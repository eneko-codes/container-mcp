# CLAUDE.md

This server manages Apple's container service through its Swift client library, under a policy the user sets in the extension's settings.

## Data

Unit tests use `FakeBackend`, which records every call and changes its state as the service would, with invented containers, images, volumes and folders in a temporary home. Never start the container service, a container or a pull, and never run `LiveServiceTests` (`CONTAINER_MCP_INTEGRATION=1`) or `container-mcp-probe` without the user: they use the real service on this Mac.

## Not sandboxed, and pinned

`container_start_system` registers the service's launch agent with `launchctl bootstrap`, which the App Sandbox refuses, so `scripts/pack.sh` signs without entitlements, runs no `check-sandbox.sh` and fails if the binary is sandboxed. The policy in `Sources/ContainerMCPCore/Policy` is therefore the boundary: every tool reaches the backend through `ToolDispatcher`, and the backend does no checks of its own. `Policy.approveRun` and `approveBuild` follow Finder aliases with `FinderAlias` before they judge a host path, and name an original only when it is inside a mount root and not protected.

Apple's container packages are a dependency on purpose, each pinned with `exact:` and checked by `PinTests` and `scripts/pack.sh`. The XPC messages of the service are Codable structs with no version negotiation, so `NativeBackend.expectedServiceVersion` and the `apple/container` pin change together, and `Package.resolved` stays committed.

## Names, confirmation and the log

- Tools read their argument names from `ToolCatalog`: `ToolName.argumentNames` is the only list of what a call may pass, and the schema's `required` decides which calls need `confirm` and `expected_name`. A new tool that runs, deletes or changes something lists both there.
- A container, volume or network has no name apart from its ID; an image is named by its reference beside its digest. `ToolDispatcher.object(_:)` builds every named object, and a tool returns its objects together with its text in `ToolDispatcher.Output`, so none can leave them out.
- `container_start` approves the stored mounts, volumes, ports and networks again with `Policy.approveStart`. Keep it in step with `approveRun`.
- The call log is the shared `CallLog`. Nothing of a command line, an environment, a build argument or an output may reach it, nor stderr: `CallLogContentTests` holds that.

## Limits

`scripts/check-limit-tests.swift` switches each limit of the policy off in turn and checks a test fails. A new limit gets a mutation there. It needs a clean working tree and rebuilds the tests for every mutation.
