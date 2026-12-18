#!/bin/bash
set -euo pipefail

NAME="container-mcp"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="$ROOT/dist/$NAME.mcpb"
rm -f "$OUT"

MANIFEST_VERSION="$(python3 -c "import json; print(json.load(open('extension/manifest.json'))['version'])")"
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
CODE_VERSION="$(sed -nE 's/.*static let version = "([^"]+)".*/\1/p' Sources/ContainerMCPCore/Server/ContainerMCPServer.swift)"
PLUGIN_VERSION="$(python3 -c "import json; print(json.load(open('plugin/.claude-plugin/plugin.json'))['version'])")"
if [ "$MANIFEST_VERSION" != "$PLIST_VERSION" ] || [ "$MANIFEST_VERSION" != "$CODE_VERSION" ] || [ "$MANIFEST_VERSION" != "$PLUGIN_VERSION" ]; then
  echo "!! version mismatch: manifest=$MANIFEST_VERSION plist=$PLIST_VERSION server=$CODE_VERSION plugin=$PLUGIN_VERSION" >&2
  exit 1
fi
echo "==> Version $MANIFEST_VERSION"

echo "==> Building $NAME (arm64)"
swift build -c release --product "$NAME"

BINARY=".build/release/$NAME"
[ -f "$BINARY" ] || { echo "!! no release binary found" >&2; exit 1; }

ARCHS="$(lipo -archs "$BINARY")"
[ "$ARCHS" = "arm64" ] || { echo "!! expected arm64 only, got: $ARCHS" >&2; exit 1; }

echo "==> Checking the embedded Info.plist survived linking"
otool -P "$BINARY" | grep -q "codes.eneko.$NAME" \
  || { echo "!! Info.plist missing from $BINARY" >&2; exit 1; }

echo "==> Staging bundle"
STAGE="$ROOT/extension"
rm -rf "$STAGE/server"
mkdir -p "$STAGE/server" "$ROOT/dist"
cp "$BINARY" "$STAGE/server/$NAME"
chmod +x "$STAGE/server/$NAME"
"$ROOT/scripts/prepare-icon.sh" Resources/icon.png "$STAGE/icon.png"

IDENTITY="${MCPB_SIGN_IDENTITY:--}"
codesign --force --identifier "codes.eneko.$NAME" --sign "$IDENTITY" "$STAGE/server/$NAME"

FLAGS=$(codesign -dv "$STAGE/server/$NAME" 2>&1 | grep -oE 'flags=[^ ]*' || true)
case "$FLAGS" in
  *linker-signed*) echo "!! still linker-signed ($FLAGS)" >&2; exit 1 ;;
  *) echo "    $FLAGS" ;;
esac

if codesign -d --entitlements - --xml "$STAGE/server/$NAME" 2>/dev/null \
  | plutil -extract 'com\.apple\.security\.app-sandbox' raw -o - - >/dev/null 2>&1; then
  echo "!! the binary is sandboxed: the container service cannot be registered from inside the App Sandbox" >&2
  exit 1
fi
echo "    not sandboxed"

otool -P "$STAGE/server/$NAME" | grep -q "codes.eneko.$NAME" \
  || { echo "!! Info.plist lost during signing" >&2; exit 1; }

echo "==> Checking the pinned packages"
python3 - <<'PYTHON'
import json, re, sys
package = open("Package.swift").read()
declared = re.findall(r'\.package\(url: "([^"]+)"[^)]*\)', package)
unpinned = [line for line in re.findall(r'\.package\([^)]*\)', package) if "exact:" not in line]
if unpinned or not declared:
    sys.exit("!! every dependency of Package.swift must be pinned with exact:")
resolved = json.load(open("Package.resolved"))
versions = {pin["identity"]: pin["state"].get("version") for pin in resolved["pins"]}
code = open("Sources/ContainerMCPNative/NativeBackend.swift").read()
expected = re.search(r'expectedServiceVersion = "([^"]+)"', code).group(1)
if versions.get("container") != expected:
    sys.exit(f"!! Package.resolved pins container {versions.get('container')} but NativeBackend expects {expected}")
print(f"    {len(declared)} packages pinned; container {expected}")
PYTHON

echo "==> Checking the tools"
"$ROOT/scripts/check-tools.sh" "$STAGE/server/$NAME" "$STAGE/manifest.json"

echo "==> Packing"
( cd "$STAGE" && zip -qrX "$OUT" manifest.json icon.png server )

MODE=$(unzip -Z "$OUT" "server/$NAME" | awk 'NR==1 {print $1}')
case "$MODE" in
  *x*) echo "    mode $MODE: executable" ;;
  *)   echo "!! executable bit lost: $MODE" >&2; exit 1 ;;
esac

echo
echo "Built $OUT ($(du -h "$OUT" | cut -f1))"
echo "Install it by opening the file with Claude."
