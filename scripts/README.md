# Scripts

- `check-limit-tests.swift`: run with `swift scripts/check-limit-tests.swift`. It switches each security limit off in the source, one at a time, and checks that a unit test fails; then restores the file. Pass words from a mutation's description to run only those. Needs a clean working tree.
- `pack.sh`: run with `make mcpb`. It builds, signs without entitlements, checks that the binary is not sandboxed, that the packages are pinned and that the tools are declared, and packs `dist/container-mcp.mcpb`.
- `check-tools.sh` and `prepare-icon.sh`: shared with the owner's other servers; the first checks the declarations of every tool, the second makes the extension's icon from the drawing.
