.PHONY: mcpb plugin-zip test

mcpb:
	./scripts/pack.sh

plugin-zip:
	mkdir -p dist
	rm -f dist/container-skills.zip
	cd plugin && zip -qrX ../dist/container-skills.zip . -x '.DS_Store' '*/.DS_Store'
	@echo "Built dist/container-skills.zip"

test:
	swift test
