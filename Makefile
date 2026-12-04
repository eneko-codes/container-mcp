.PHONY: mcpb plugin-zip test

# The server as a Claude desktop extension. The desktop app runs it on this Mac and relays
# tool calls to it from chat, Cowork and the Code tab; chats run in a Linux VM, where a
# plugin's local server could never reach the container service.
mcpb:
	# A failed run must not leave an earlier bundle behind that looks like this one.
	rm -f dist/container-mcp.mcpb
	swift build -c release --product container-mcp
	# Apple silicon only: a stray extra architecture would otherwise ship without an error.
	archs=$$(lipo -archs .build/release/container-mcp); [ "$$archs" = "arm64" ] \
		|| { echo "expected arm64 only, got: $$archs" >&2; exit 1; }
	plutil -convert xml1 -o /dev/null extension/manifest.json
	rm -rf extension/server
	mkdir -p extension/server dist
	cp .build/release/container-mcp extension/server/container-mcp
	chmod +x extension/server/container-mcp
	# The linker's signature carries no designated requirement. A fixed identifier stands
	# in for the bundle identifier this binary has no Info.plist for; MCPB_SIGN_IDENTITY
	# picks a real identity, and ad hoc is the default.
	codesign --force --identifier codes.eneko.container-mcp --sign "$${MCPB_SIGN_IDENTITY:--}" extension/server/container-mcp
	# macOS treats a binary still flagged linker-signed as signed by nobody.
	flags=$$(codesign -dv extension/server/container-mcp 2>&1 | grep -oE 'flags=[^ ]*'); echo "$$flags"; \
		case "$$flags" in *linker-signed*) echo "still linker-signed" >&2; exit 1 ;; esac
	codesign -d -r- extension/server/container-mcp 2>&1 | grep '^designated' \
		|| echo "no designated requirement: an ad-hoc signature, tied to this build's hash"
	cd extension && zip -qrX ../dist/container-mcp.mcpb manifest.json server
	# The installer must keep the executable bit, so the archive must at least record it.
	unzip -Z dist/container-mcp.mcpb server/container-mcp \
		| awk 'NR==1 && $$1 !~ /x/ { print "executable bit lost"; exit 1 } END { if (NR == 0) { print "server/container-mcp missing from the bundle"; exit 1 } }'
	@echo "Built dist/container-mcp.mcpb"

# The skills plugin, which carries no server, as a zip for Customize > Plugins > Upload.
plugin-zip:
	mkdir -p dist
	rm -f dist/container-mcp-skills.zip
	cd plugin && zip -qrX ../dist/container-mcp-skills.zip . -x '.DS_Store' '*/.DS_Store'
	@echo "Built dist/container-mcp-skills.zip"

test:
	swift test
