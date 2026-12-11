# Super Explorer — build, test, bundle, run.
#
#   make build   swift build
#   make test    unit tests only (CoreTests; skips the e2e suite)
#   make app     build + assemble dist/Super Explorer.app (Info.plist, icon, ad-hoc codesign)
#   make run     make app, then open it
#   make e2e     make app, then run Tests/E2ETests against the bundle
#   make clean   remove .build and dist
#
# CONFIG=release for an optimised app (default: debug).

CONFIG   ?= debug
APP_NAME := Super Explorer
EXE      := SuperExplorer
APP      := dist/$(APP_NAME).app

.PHONY: build test app run e2e clean

build:
	swift build -c $(CONFIG)

test:
	swift test --skip E2ETests

app: build
	@set -e; \
	BIN="$$(swift build -c $(CONFIG) --show-bin-path)"; \
	rm -rf "$(APP)"; \
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"; \
	cp "$$BIN/$(EXE)" "$(APP)/Contents/MacOS/$(EXE)"; \
	cp Resources/Info.plist "$(APP)/Contents/Info.plist"; \
	cp Resources/icon.icns "$(APP)/Contents/Resources/icon.icns"; \
	for d in Resources/*.lproj; do [ -d "$$d" ] && cp -R "$$d" "$(APP)/Contents/Resources/"; done; true; \
	printf 'APPL????' > "$(APP)/Contents/PkgInfo"; \
	codesign --force --sign - --timestamp=none "$(APP)"; \
	codesign --verify --strict "$(APP)"; \
	echo "built $(APP)"

run: app
	open "$(APP)"

e2e: app
	swift test --filter E2ETests

clean:
	rm -rf .build dist
