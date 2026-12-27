BUILD := build
PRODUCT := Clips
APP := $(BUILD)/$(PRODUCT).app
CONTENT := $(APP)/Contents
SWIFT := xcrun swiftc
ARCH := $(shell uname -m)
MIN_arm64 := 13.0
MIN_x86_64 := 14.0
BASE_FLAGS := -swift-version 5 -parse-as-library -warnings-as-errors
FLAGS := $(BASE_FLAGS) -target $(ARCH)-apple-macosx$(MIN_$(ARCH))
RELEASE_FLAGS := $(BASE_FLAGS) -Osize -whole-module-optimization -Xlinker -fatal_warnings
SOURCES := $(sort $(wildcard Sources/*.swift))
LIB := $(filter-out Sources/Main.swift,$(SOURCES))
# The public certificate fingerprint keeps the Keychain identity stable across local releases.
# Development builds stay ad hoc. The update signing key is separate.
RELEASE_IDENTITY := 10B4DC4404F22684E58B84ADECE9BDFE9D98261F
SIGN_IDENTITY ?= -
export SIGN_IDENTITY RELEASE_IDENTITY NOTARY_PROFILE
STRINGS := $(wildcard Resources/*.lproj/InfoPlist.strings Resources/*.lproj/Localizable.strings)
TIMESTAMP := $(if $(filter - $(RELEASE_IDENTITY),$(SIGN_IDENTITY)),--timestamp=none,--timestamp)

.PHONY: force measure test-release preflight render-check notarized-update-feed checksums verify-checksums strict app test run check verify preview zip dmg installer installer-check update-check update-feed package clean format lint
app: $(CONTENT)/_CodeSignature/CodeResources

$(BUILD):
	mkdir -p $@

check:
	$(SWIFT) $(FLAGS) -typecheck $(SOURCES)

$(BUILD)/Clips-%: $(SOURCES) Makefile | $(BUILD)
	$(SWIFT) $(RELEASE_FLAGS) -target $*-apple-macosx$(MIN_$*) $(SOURCES) -o $@

$(BUILD)/Clips: $(BUILD)/Clips-arm64 $(BUILD)/Clips-x86_64
	xcrun lipo -create $^ -output $@
	# Keep the per-architecture binaries for diagnostics. Ship no local debug symbols.
	xcrun strip -S -x $@

$(BUILD)/Clips.icns: Tools/Icon.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) Tools/Icon.swift -o $(BUILD)/icon
	$(BUILD)/icon $(BUILD)/Clips.iconset
	iconutil -c icns $(BUILD)/Clips.iconset -o $(BUILD)/Icon-stage.icns
	$(BUILD)/icon $(BUILD)/Icon-stage.icns --pack
	mv $(BUILD)/Icon-stage.icns $@

# Changing identity also invalidates a previously signed bundle.
$(BUILD)/sign-identity: force | $(BUILD)
	@printf '%s\n' "$$SIGN_IDENTITY" | cmp -s - "$@" || printf '%s\n' "$$SIGN_IDENTITY" > "$@"

$(CONTENT)/_CodeSignature/CodeResources: $(BUILD)/sign-identity $(BUILD)/Clips $(BUILD)/Clips.icns Resources/Info.plist $(STRINGS) Makefile
	plutil -lint -- Resources/Info.plist
	mkdir -p $(CONTENT)/MacOS $(CONTENT)/Resources
	cp Resources/Info.plist $(CONTENT)/
	cp $(BUILD)/Clips $(CONTENT)/MacOS/
	cp $(BUILD)/Clips.icns $(CONTENT)/Resources/
	plutil -lint -- $(STRINGS)
	for strings in $(STRINGS); do mkdir -p "$(CONTENT)/$$(dirname "$$strings")"; cp "$$strings" "$(CONTENT)/$$strings"; done
	codesign --force --options runtime $(TIMESTAMP) --sign "$(SIGN_IDENTITY)" $(APP)

verify: app
	codesign --verify --strict --all-architectures --verbose=2 $(APP)
	xcrun lipo $(CONTENT)/MacOS/Clips -verify_arch arm64
	xcrun lipo $(CONTENT)/MacOS/Clips -verify_arch x86_64
	plutil -lint -- $(CONTENT)/Info.plist
	Tools/CheckPlatforms.sh $(APP)

$(BUILD)/Resources/.ready: $(STRINGS) Makefile | $(BUILD)
	for file in $(STRINGS); do mkdir -p "$(BUILD)/$$(dirname "$$file")"; cp "$$file" "$(BUILD)/$$file"; done
	touch $@

$(BUILD)/tests: $(LIB) $(wildcard Tests/*.swift) Tools/Samples.swift Makefile $(BUILD)/Resources/.ready | $(BUILD)
	$(SWIFT) $(FLAGS) -D CLIPS_TESTS $(LIB) Tests/*.swift Tools/Samples.swift -o $@

test: $(BUILD)/tests
	$(BUILD)/tests --sources "$(CURDIR)/Sources"

$(BUILD)/release-tests: $(LIB) $(wildcard Tests/*.swift) Tools/Samples.swift Makefile $(BUILD)/Resources/.ready | $(BUILD)
	$(SWIFT) $(RELEASE_FLAGS) -target $(ARCH)-apple-macosx$(MIN_$(ARCH)) -D CLIPS_TESTS $(LIB) Tests/*.swift Tools/Samples.swift -o $@

$(BUILD)/measure-bin: $(LIB) Tools/Measure.swift Tools/Samples.swift Makefile $(BUILD)/Resources/.ready | $(BUILD)
	$(SWIFT) $(RELEASE_FLAGS) -target $(ARCH)-apple-macosx$(MIN_$(ARCH)) -D METRICS $(LIB) Tools/Measure.swift Tools/Samples.swift -o $@

measure: $(BUILD)/release-tests $(BUILD)/measure-bin
	Tools/Measure.sh quick

.PHONY: measure-long
measure-long: $(BUILD)/measure-bin
	Tools/Measure.sh long

test-release: $(BUILD)/release-tests
	$(BUILD)/release-tests

strict:
	$(SWIFT) $(FLAGS) -strict-concurrency=complete -typecheck $(SOURCES)

# Use the actual 1.0.2 client, its storage model and its original relaunch protocol.
$(BUILD)/update-legacy: Tools/UpdateChecks.swift Makefile | $(BUILD)
	mkdir -p $(BUILD)/legacy
	git archive v1.0.2 Sources | tar -xf - -C $(BUILD)/legacy
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK -D ORIGINAL_FIXTURE $(BUILD)/legacy/Sources/*.swift Tools/UpdateChecks.swift -o $@

$(BUILD)/update-110: Tools/UpdateChecks.swift Makefile | $(BUILD)
	mkdir -p $(BUILD)/from-110
	git archive v1.1.0 Sources | tar -xf - -C $(BUILD)/from-110
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK -D PREVIOUS_110 $(BUILD)/from-110/Sources/*.swift Tools/UpdateChecks.swift -o $@

$(BUILD)/update-111: Tools/UpdateChecks.swift Makefile | $(BUILD)
	mkdir -p $(BUILD)/from-111
	git archive v1.1.1 Sources | tar -xf - -C $(BUILD)/from-111
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK -D PREVIOUS_111 $(BUILD)/from-111/Sources/*.swift Tools/UpdateChecks.swift -o $@

$(BUILD)/update-112: Tools/UpdateChecks.swift Makefile | $(BUILD)
	mkdir -p $(BUILD)/from-112
	git archive v1.1.2 Sources | tar -xf - -C $(BUILD)/from-112
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK -D PREVIOUS_112 $(BUILD)/from-112/Sources/*.swift Tools/UpdateChecks.swift -o $@

$(BUILD)/update-113: Tools/UpdateChecks.swift Makefile | $(BUILD)
	mkdir -p $(BUILD)/from-113
	git archive v1.1.3 Sources | tar -xf - -C $(BUILD)/from-113
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK -D PREVIOUS_113 $(BUILD)/from-113/Sources/*.swift Tools/UpdateChecks.swift -o $@

$(BUILD)/update-114: Tools/UpdateChecks.swift Makefile | $(BUILD)
	mkdir -p $(BUILD)/from-114
	git archive v1.1.4 Sources | tar -xf - -C $(BUILD)/from-114
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK -D PREVIOUS_114 $(BUILD)/from-114/Sources/*.swift Tools/UpdateChecks.swift -o $@

$(BUILD)/update-old: $(SOURCES) Tools/UpdateChecks.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK $(SOURCES) Tools/UpdateChecks.swift -o $@

$(BUILD)/update-new: $(SOURCES) Tools/UpdateChecks.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) -D UPDATE_CHECK -D UPDATED_FIXTURE $(SOURCES) Tools/UpdateChecks.swift -o $@

$(BUILD)/update-fixture: Sources/Release.swift Sources/UpdateInstallation.swift Tools/UpdateFixture.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) Sources/Release.swift Sources/UpdateInstallation.swift Tools/UpdateFixture.swift -o $@

update-check: $(BUILD)/update-legacy $(BUILD)/update-110 $(BUILD)/update-111 $(BUILD)/update-112 $(BUILD)/update-113 $(BUILD)/update-114 $(BUILD)/update-old $(BUILD)/update-new $(BUILD)/update-fixture $(BUILD)/Clips.icns
	Tools/UpdateCheck.sh

$(BUILD)/sign-update: Sources/Release.swift Tools/SignUpdate.swift | $(BUILD)
	$(SWIFT) $(FLAGS) Sources/Release.swift Tools/SignUpdate.swift -o $@

$(BUILD)/verify-feed: Sources/Release.swift Tools/VerifyFeed.swift | $(BUILD)
	$(SWIFT) $(FLAGS) $^ -o $@

checksums: $(BUILD)/verify-feed
	$(BUILD)/verify-feed Resources/Info.plist $(BUILD)
	Tools/Checksums.sh write

verify-checksums: $(BUILD)/verify-feed
	Tools/Checksums.sh verify
	$(BUILD)/verify-feed Resources/Info.plist $(BUILD)

# The GUI checks run in sequence in a logged-in macOS session.
preflight:
	$(MAKE) lint check strict test test-release
	Tools/ChecksumChecks.sh
	$(MAKE) measure
	$(MAKE) rollback-check update-check
	$(MAKE) render-check

# Check each shipped bundle against the expected identity before signing the feed.
.PHONY: verify-release-identity
verify-release-identity:
	Tools/VerifyReleaseIdentity.sh "$(RELEASE_IDENTITY)"

update-feed: $(BUILD)/sign-update
	$(MAKE) SIGN_IDENTITY="$(RELEASE_IDENTITY)" preflight
	$(MAKE) verify-release-identity
	$(BUILD)/sign-update $(CONTENT)/Info.plist $(BUILD)/Clips.zip $(BUILD)/Clips-update.json
	$(MAKE) checksums

notarized-update-feed:
	Tools/Notarize.sh check
	$(MAKE) preflight $(BUILD)/sign-update
	Tools/Notarize.sh submit
	$(BUILD)/sign-update $(CONTENT)/Info.plist $(BUILD)/Clips.zip $(BUILD)/Clips-update.json
	$(MAKE) checksums

$(BUILD)/preview-bin: $(SOURCES) Tools/Preview.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) -D PREVIEW $(SOURCES) Tools/Preview.swift -o $@

$(BUILD)/Preview.app/Contents/MacOS/Clips: $(BUILD)/Clips.icns $(BUILD)/preview-bin Resources/Info.plist $(STRINGS) Makefile
	mkdir -p $(BUILD)/Preview.app/Contents/MacOS $(BUILD)/Preview.app/Contents/Resources
	cp Resources/Info.plist $(BUILD)/Preview.app/Contents/
	plutil -replace CFBundleIdentifier -string dev.wstrl.Clips.preview $(BUILD)/Preview.app/Contents/Info.plist
	cp $(BUILD)/Clips.icns $(BUILD)/Preview.app/Contents/Resources/
	for file in $(STRINGS); do mkdir -p "$(BUILD)/Preview.app/Contents/$$(dirname "$$file")"; cp "$$file" "$(BUILD)/Preview.app/Contents/$$file"; done
	cp $(BUILD)/preview-bin $(BUILD)/Preview.app/Contents/MacOS/Clips
	codesign --force --timestamp=none --sign - $(BUILD)/Preview.app
.PHONY: inspect
inspect: $(BUILD)/Preview.app/Contents/MacOS/Clips
	open -n $(BUILD)/Preview.app --args --inspect

preview: verify $(BUILD)/Preview.app/Contents/MacOS/Clips
	$(BUILD)/Preview.app/Contents/MacOS/Clips --preview "$(CURDIR)/build/preview"

$(BUILD)/compare-previews: Tools/ComparePreviews.swift | $(BUILD)
	$(SWIFT) $(FLAGS) $< -o $@

render-check: $(BUILD)/compare-previews
	$(MAKE) package
	$(MAKE) preview
	$(BUILD)/compare-previews docs $(BUILD)/preview

run: verify
	open $(APP)

zip: verify
	ditto -c -k --sequesterRsrc --keepParent $(APP) $(BUILD)/Clips.zip

# Only the optional Finder disk image uses Python. Neither installer needs it to run.
$(BUILD)/installer-python/ready: Tools/installer-requirements.txt | $(BUILD)
	python3 -m venv $(BUILD)/installer-python
	$(BUILD)/installer-python/bin/python -m pip --disable-pip-version-check install --only-binary=:all: --require-hashes -r $<
	touch $@

dmg: zip $(BUILD)/installer-python/ready
	Tools/Package.sh dmg

installer: zip
	SIGN_IDENTITY="$(SIGN_IDENTITY)" Tools/InstallerBuild.sh release

installer-check: zip
	Tools/InstallerBuild.sh check

package: verify zip dmg installer installer-check $(BUILD)/tests
	Tools/Package.sh verify
	$(BUILD)/tests --check-build "$(CURDIR)/$(APP)"

lint:
	xcrun swift-format lint --strict Sources/*.swift Tests/*.swift Tools/*.swift

format:
	xcrun swift-format format --in-place Sources/*.swift Tests/*.swift Tools/*.swift

clean:
	rm -rf $(BUILD)

.PHONY: ventura-check ventura-candidate
ventura-check:
	Tools/CheckVentura.sh

ventura-candidate:
	Tools/CheckVentura.sh candidate

.PHONY: rollback-check
$(BUILD)/rollback-current: $(LIB) Tools/RollbackCheck.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) $(LIB) Tools/RollbackCheck.swift -o $@

$(BUILD)/rollback-104: Tools/RollbackCheck.swift Makefile | $(BUILD)
	mkdir -p $(BUILD)/rollback-104-src
	rm -f $(BUILD)/rollback-104-src/Sources/Main.swift
	git archive v1.0.4 Sources ':!Sources/Main.swift' | tar -xf - -C $(BUILD)/rollback-104-src
	$(SWIFT) $(FLAGS) -D RETIRING $(BUILD)/rollback-104-src/Sources/*.swift Tools/RollbackCheck.swift -o $@

rollback-check: $(BUILD)/rollback-current $(BUILD)/rollback-104
	@set -eu; umask 077; stage=$$(mktemp -d "$${TMPDIR:-/tmp}/Clips-rollback.XXXXXXXX"); \
	trap 'rm -rf "$$stage"' EXIT; $(BUILD)/rollback-current "$$stage" $(BUILD)/rollback-104
