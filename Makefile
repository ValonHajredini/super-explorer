# Super Explorer — build, test, bundle, run.
#
#   make build   swift build
#   make test    unit tests only (CoreTests; skips the e2e suite)
#   make app     build + assemble dist/Super Explorer.app (Info.plist, icon, ad-hoc codesign)
#   make run     make app, then open it
#   make e2e     make app, then run Tests/E2ETests against the bundle
#   make clean   remove .build and dist
#
#   make release       an optimised, ad-hoc signed dist/release/Super Explorer.app that ignores every SE_* variable (R2)
#   make dmg           release + dist/Super Explorer-<version>.dmg (the app and an Applications link)
#   make verify-dmg    attach the .dmg, check the signature, the Info.plist and the layout, detach
#   (SIGN_ID="Developer ID Application: …" signs with that identity instead of ad hoc; nothing is notarized or uploaded)
#
# CONFIG=release for an optimised app (default: debug).

CONFIG      ?= debug
APP_NAME    := Super Explorer
EXE         := SuperExplorer
APP         := dist/$(APP_NAME).app
VERSION     := $(shell tr -d '[:space:]' < VERSION)
RELEASE_APP := dist/release/$(APP_NAME).app
DMG         := dist/$(APP_NAME)-$(VERSION).dmg
# set by `make release` only: stamps SEDistributionBuild into the Info.plist
STAMP_FLAGS :=

.PHONY: build test app run e2e clean release dmg verify-dmg superdrop-bench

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
	scripts/stamp-version.sh "$(APP)/Contents/Info.plist" $(STAMP_FLAGS); \
	cp Resources/icon.icns "$(APP)/Contents/Resources/icon.icns"; \
	cp Resources/ThirdPartyNotices.txt "$(APP)/Contents/Resources/"; \
	mkdir -p "$(APP)/Contents/Resources/welcome" && cp Resources/welcome/*.jpg "$(APP)/Contents/Resources/welcome/"; \
	for d in Resources/*.lproj; do [ -d "$$d" ] && cp -R "$$d" "$(APP)/Contents/Resources/"; done; true; \
	printf 'APPL????' > "$(APP)/Contents/PkgInfo"; \
	HELPER="$(APP)/Contents/Library/LoginItems/Super Drop.app"; \
	mkdir -p "$$HELPER/Contents/MacOS" "$$HELPER/Contents/Resources"; \
	cp "$$BIN/SuperDropHelper" "$$HELPER/Contents/MacOS/SuperDropHelper"; \
	cp Resources/SuperDropHelper-Info.plist "$$HELPER/Contents/Info.plist"; \
	scripts/stamp-version.sh "$$HELPER/Contents/Info.plist" $(STAMP_FLAGS); \
	cp Resources/icon.icns "$$HELPER/Contents/Resources/icon.icns"; \
	printf 'APPL????' > "$$HELPER/Contents/PkgInfo"; \
	codesign --force --sign - --timestamp=none "$$HELPER"; \
	codesign --force --sign - --timestamp=none "$(APP)"; \
	codesign --verify --strict "$(APP)"; \
	echo "built $(APP)"

# NB8: Super Drop's speed budgets over loopback (1 GiB file, 10,000 x 100 KiB, 10,000 x 2 KiB, the line count), headless on this Mac: run it before every release.
# Exits non-zero when a budget is missed. ~1 minute.
superdrop-bench:
	@SE_BENCH=1 SE_BENCH_BUDGET=1 SE_BENCH_RUNS=3 SE_BENCH_LOAD="$$(uptime | sed 's/.*averages: //')" swift test --skip E2ETests --filter NB8_SuperDropBenchTests 2>&1 | tee /private/tmp/se-superdrop-bench.log | grep "NB8 BENCH" ; \
	grep -q "Test run with .* passed\|Test theThreeCases.* passed" /private/tmp/se-superdrop-bench.log && ! grep -q "MISSED\|✘" /private/tmp/se-superdrop-bench.log

run: app
	open "$(APP)"

e2e: app
	swift test --filter E2ETests

clean:
	rm -rf .build dist

# R2 · Ship it. Same recipe as `app`, with a release configuration, in its own folder (so it never replaces the bundle the e2e
# suite drives), marked as an installed app (SEDistributionBuild) and signed by scripts/sign-app.sh.
release: CONFIG      := release
release: APP         := $(RELEASE_APP)
release: STAMP_FLAGS := --distribution
release: app
	@scripts/sign-app.sh "$(RELEASE_APP)" "$(SIGN_ID)"
	@echo "release build $(VERSION): $(RELEASE_APP)"

dmg: release
	@scripts/make-dmg.sh "$(RELEASE_APP)" "$(DMG)" "$(SIGN_ID)"

# The disk image for other Macs: signed with a Developer ID, app and image notarized and stapled, so it opens without the
# "unidentified developer" warning. Uploads both to Apple's notary service (scripts/notarize.sh says which variables it needs).
#   make notarized-dmg SIGN_ID="Developer ID Application: …" NOTARY_KEY_ID=… NOTARY_ISSUER=…
notarized-dmg: release
	@test -n "$(SIGN_ID)" || { echo "notarized-dmg: SIGN_ID is not set" >&2; exit 1; }
	@scripts/notarize.sh "$(RELEASE_APP)"
	@scripts/make-dmg.sh "$(RELEASE_APP)" "$(DMG)" "$(SIGN_ID)"
	@scripts/notarize.sh "$(DMG)"

verify-dmg:
	@scripts/verify-dmg.sh "$(DMG)"
