# Fila — Xcode build, macOS harness, and sandboxed IPA packaging.

# Shared Xcode products must not be rebuilt while another wrapper copies them.
.NOTPARALLEL:

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

ROOT_DIR            := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
PROJECT             := $(ROOT_DIR)/Fila.xcodeproj
SCHEME              := Fila
CONFIGURATION       ?= Release
DERIVED_DATA        ?= /private/tmp/fila-deriveddata
APP_BUNDLE          := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)-iphoneos/Fila.app
# The sandboxed composition is the app target packaged as an .ipa. It builds
# into its own DerivedData: the full `Fila` target also produces Fila.app, and
# a shared products directory would let one build's frameworks and receipt be
# packaged as the other's.
SANDBOX_SCHEME      := FilaSandboxed
SANDBOX_DERIVED_DATA ?= $(DERIVED_DATA)-sandboxed
SANDBOX_APP_BUNDLE  := $(SANDBOX_DERIVED_DATA)/Build/Products/$(CONFIGURATION)-iphoneos/Fila.app
SIMULATOR_APP       := $(DERIVED_DATA)/Build/Products/Debug-iphonesimulator/Fila.app
SIMULATOR           ?= booted
APP_BUNDLE_ID       := wiki.qaq.fila
PROJECT_OBJECT_VERSION := 77

PACKAGE_DIR         := $(ROOT_DIR)/Packages/FilaKit
CONFIG_DIR          := $(ROOT_DIR)/Configuration
VERSION_CONFIG      := $(CONFIG_DIR)/Version.xcconfig
BASE_CONFIG         := $(CONFIG_DIR)/Base.xcconfig
xcconfig_setting     = $(strip $(shell awk -F= '$$1 ~ /^[[:space:]]*$(1)[[:space:]]*$$/ { gsub(/[[:space:]]/, "", $$2); print $$2; exit }' "$(VERSION_CONFIG)"))
base_xcconfig_setting = $(strip $(shell awk -F= '$$1 ~ /^[[:space:]]*$(1)[[:space:]]*$$/ { gsub(/[[:space:]]/, "", $$2); print $$2; exit }' "$(BASE_CONFIG)"))
APP_VERSION         := $(call xcconfig_setting,MARKETING_VERSION)
BUILD_NUMBER        := $(call xcconfig_setting,CURRENT_PROJECT_VERSION)
MINIMUM_IOS_VERSION := $(call base_xcconfig_setting,IPHONEOS_DEPLOYMENT_TARGET)
# The SDK a device build links against decides how the app is laid out on an
# iPhone Duo, whatever the deployment target says. Built against the iOS 27.0
# SDK or earlier, the app stops short of the inner display's status-bar edge
# and its bars stay horizontal; from 27.1 it fills the display and its bar
# items stand on a vertical bar beside the content. Every device build and
# every package is made against at least this SDK; DEVELOPER_DIR picks the
# Xcode that provides it. The simulator is not held to it.
MINIMUM_IPHONEOS_SDK := 27.1

# The sandboxed composition: the same shell sources and the same shared
# frameworks, linked without the privileged, applications and music modules,
# so the archive a free developer account re-signs carries no private API and
# no jailbreak entitlement.
IPA_OUTPUT          ?= $(ROOT_DIR)/build/Packages/Fila_$(APP_VERSION).ipa

XCODEBUILD_WRAPPER  := $(ROOT_DIR)/Scripts/run-xcodebuild.sh
IPA_PACKAGER        := $(ROOT_DIR)/Scripts/package-ipa.sh
IPA_VERIFIER        := $(ROOT_DIR)/Scripts/verify-ipa.sh
VERSION_APPLIER     := $(ROOT_DIR)/Scripts/apply-version.sh
UI_LIBRARY_CHECK    := $(ROOT_DIR)/Scripts/check-ui-libraries.sh
LOCALIZATION_CHECK  := $(ROOT_DIR)/Scripts/check-localization.sh
STALE_STRINGS       := $(ROOT_DIR)/Scripts/remove-stale-strings.py
EXTRACTED_STRINGS   := $(ROOT_DIR)/Scripts/check-extracted-strings.py
ACCESSIBILITY_CHECK := $(ROOT_DIR)/Scripts/check-accessibility.py
ARCH_CHECK          := $(ROOT_DIR)/Scripts/check-architecture.py
FLOOR_AUDIT         := $(ROOT_DIR)/Scripts/audit-ios-floor.sh
WEBUI_BUILDER       := $(ROOT_DIR)/Scripts/build-webui.sh

# Every Swift source this repo writes: the two app compositions, the shared
# module frameworks, the daemon, the two helpers and the package. The
# vendored SMBClient is upstream's, and tests ship to nobody, so neither is
# gated. Scripts that find their own roots take none of this.
SWIFT_SOURCE_ROOTS  := $(ROOT_DIR)/Fila $(ROOT_DIR)/Frameworks $(ROOT_DIR)/Filad \
	$(ROOT_DIR)/FilaArchive $(ROOT_DIR)/FilaSaveAction \
	$(ROOT_DIR)/Packages/FilaKit/Sources

INFO_PLIST_SUPPLEMENT := $(ROOT_DIR)/Packaging/Fila-Info.plist
SAVE_ACTION_INFO_PLIST := $(ROOT_DIR)/Packaging/FilaSaveAction-Info.plist
APP_GROUP_ENTITLEMENTS := $(ROOT_DIR)/Packaging/AppGroup.entitlements

# Recursively expanded: the sandboxed recipe points XCODEBUILD_DERIVED_DATA
# at its own directory with a target-specific variable.
XCODEBUILD_DERIVED_DATA = $(DERIVED_DATA)
XCODEBUILD_BASE = $(XCODEBUILD_WRAPPER) \
	-project "$(PROJECT)" \
	-derivedDataPath "$(XCODEBUILD_DERIVED_DATA)" \
	-skipMacroValidation \
	-skipPackagePluginValidation \
	ARCHS=arm64 \
	ONLY_ACTIVE_ARCH=YES \
	ENABLE_DEBUG_DYLIB=NO
XCODEBUILD = $(XCODEBUILD_BASE) \
	CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
# CoreSimulator needs Xcode's linker-created entitlement section. Ad-hoc
# signing needs no developer identity, team or provisioning profile here.
SIMULATOR_XCODEBUILD = $(XCODEBUILD_BASE) \
	CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=""

ifeq ($(APP_VERSION),)
$(error MARKETING_VERSION is missing from Configuration/Version.xcconfig)
endif
ifeq ($(BUILD_NUMBER),)
$(error CURRENT_PROJECT_VERSION is missing from Configuration/Version.xcconfig)
endif

.PHONY: all help print-version print-build-number print-ipa-path \
	set-version bump-build require-sdk check remove-stale harness build-sandboxed compile-sandboxed sim webui \
	_build-ios-sandboxed _packages-sandboxed ipa clean

all: ipa

help:
	@echo "Fila:"
	@echo "  harness     Run the FilaKit tests on macOS (no device, no simulator)"
	@echo "  check       Validate the Xcode project and packaging inputs"
	@echo "  require-sdk Refuse a device build against an iPhoneOS SDK older than $(MINIMUM_IPHONEOS_SDK)"
	@echo "  remove-stale  Delete stale keys from every string catalogue (check does this too)"
	@echo "  build-sandboxed  Build the unsigned sandboxed Fila.app (FilaSandboxed) for iPhoneOS"
	@echo "  compile-sandboxed  Check and compile the sandboxed composition; CI runs harness separately"
	@echo "  sim         Build Debug and launch the app on the booted simulator"
	@echo "  ipa         Build and package the sandboxed composition for AltStore/SideStore/Sideloadly"
	@echo "  set-version Write VERSION=x.y.z [BUILD=n] into Configuration/Version.xcconfig"
	@echo "  clean       Remove derived data and generated packages"

print-version:
	@echo "$(APP_VERSION)"

print-build-number:
	@echo "$(BUILD_NUMBER)"

print-ipa-path:
	@echo "$(IPA_OUTPUT)"

set-version:
	@test -n "$(VERSION)" || { echo "usage: make set-version VERSION=1.2.3 [BUILD=42]" >&2; exit 64; }
	@"$(VERSION_APPLIER)" "$(VERSION)" $(BUILD)

# Every build gets its own number, so a device can say which build it runs.
# CI is exempt: the workflow pins the build number to its run number, and a
# bump there would ship an artifact that disagrees with the tag.
bump-build:
	@if [ -n "$${CI:-}" ]; then echo "==> CI: keeping build $(BUILD_NUMBER)"; else \
		"$(VERSION_APPLIER)" "$(APP_VERSION)" $$(( $(BUILD_NUMBER) + 1 )) >/dev/null; \
		echo "==> build $$(( $(BUILD_NUMBER) + 1 ))"; fi

# Refuses a device build against an iPhoneOS SDK older than
# MINIMUM_IPHONEOS_SDK, before anything is compiled: the package would install
# and run, and only an iPhone Duo would show the difference.
require-sdk:
	@sdk="$$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || true)"; \
	python3 -c 'import sys; v = lambda s: tuple(int(p) for p in s.split(".")); sys.exit(0 if v(sys.argv[1]) >= v(sys.argv[2]) else 1)' \
		"$${sdk:-0}" "$(MINIMUM_IPHONEOS_SDK)" 2>/dev/null \
		|| { echo "error: device builds need the iOS $(MINIMUM_IPHONEOS_SDK) SDK or later; $$(xcode-select -p) provides '$${sdk:-none}'. Select a newer Xcode or set DEVELOPER_DIR." >&2; exit 69; }

# A stale key is one Xcode can no longer find a call site for. `check` prunes
# them here so the catalogue never carries the marker; under CI it reports and
# fails instead, because a CI run must not rewrite the tree it is checking.
remove-stale:
	@"$(STALE_STRINGS)"

check:
	@command -v xcodebuild >/dev/null || { echo "error: xcodebuild is required" >&2; exit 69; }
	@command -v ldid >/dev/null || { echo "error: ldid is required" >&2; exit 69; }
	@command -v zip >/dev/null || { echo "error: zip is required" >&2; exit 69; }
	@test -d "$(PROJECT)" || { echo "error: Fila.xcodeproj is missing" >&2; exit 66; }
	@test -f "$(PACKAGE_DIR)/Package.swift" || { echo "error: Packages/FilaKit/Package.swift is missing" >&2; exit 66; }
	@for script in "$(IPA_PACKAGER)" "$(IPA_VERIFIER)" "$(VERSION_APPLIER)" "$(XCODEBUILD_WRAPPER)" "$(UI_LIBRARY_CHECK)" "$(LOCALIZATION_CHECK)" "$(STALE_STRINGS)" "$(ACCESSIBILITY_CHECK)" "$(ARCH_CHECK)" "$(WEBUI_BUILDER)" "$(FLOOR_AUDIT)"; do \
		test -x "$$script" || { echo "error: $$script is not executable" >&2; exit 66; }; \
	done
	@for xcconfig in Version Base Development Release; do \
		test -f "$(CONFIG_DIR)/$$xcconfig.xcconfig" || { echo "error: Configuration/$$xcconfig.xcconfig is missing" >&2; exit 66; }; \
	done
	@[[ "$(APP_VERSION)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$$ ]] || { echo "error: MARKETING_VERSION must look like 1.2.3, got '$(APP_VERSION)'" >&2; exit 65; }
	@[[ "$(BUILD_NUMBER)" =~ ^[0-9]+$$ ]] || { echo "error: CURRENT_PROJECT_VERSION must be an integer, got '$(BUILD_NUMBER)'" >&2; exit 65; }
	@[[ "$(MINIMUM_IOS_VERSION)" =~ ^[0-9]+\.[0-9]+$$ ]] || { echo "error: IPHONEOS_DEPLOYMENT_TARGET must look like 18.0, got '$(MINIMUM_IOS_VERSION)'" >&2; exit 65; }
	@grep -qE '(MARKETING_VERSION|CURRENT_PROJECT_VERSION) =' "$(PROJECT)/project.pbxproj" \
		&& { echo "error: versions must live in Configuration/Version.xcconfig, not project.pbxproj" >&2; exit 65; } || true
	@grep -q 'IPHONEOS_DEPLOYMENT_TARGET' "$(PROJECT)/project.pbxproj" \
		&& { echo "error: deployment target must live in Configuration/Base.xcconfig, not project.pbxproj" >&2; exit 65; } || true
	@objver="$$(sed -n 's/^[[:space:]]*objectVersion = \([0-9]*\);.*/\1/p' "$(PROJECT)/project.pbxproj")"; \
		[[ "$$objver" == "$(PROJECT_OBJECT_VERSION)" ]] || { echo "error: project.pbxproj objectVersion must stay $(PROJECT_OBJECT_VERSION) so Xcode 16+ can read it, got '$$objver' (newer Xcode rewrites it on save)" >&2; exit 65; }
	@plutil -lint "$(APP_GROUP_ENTITLEMENTS)" "$(INFO_PLIST_SUPPLEMENT)" "$(SAVE_ACTION_INFO_PLIST)"
	@targets="$$(xcodebuild -project "$(PROJECT)" -list)" || exit $$?; \
	for target in Filad FilaArchive Fila FilaSandboxed FilaCore FilaLocal FilaPrivileged FilaApplications FilaMusicLibrary FilaSMB FilaWebDAV; do \
		grep -Eq "^[[:space:]]*$$target[[:space:]]*$$" <<<"$$targets" \
			|| { echo "error: missing Xcode target $$target" >&2; exit 65; }; \
	done
	@"$(UI_LIBRARY_CHECK)"
	@if [ -n "$${CI:-}" ]; then "$(STALE_STRINGS)" --check; else "$(STALE_STRINGS)"; fi
	@"$(LOCALIZATION_CHECK)"
	@"$(ACCESSIBILITY_CHECK)" $(SWIFT_SOURCE_ROOTS)
	@"$(ARCH_CHECK)"
	@Scripts/check-process-launch.sh

# The FilaKit tests, on the Mac, against a real filesystem. This is where a
# guard mistake or a copy that loses an xattr gets caught, and it needs neither
# a device nor a simulator — which is the whole reason the file layer lives in a
# package instead of inside the daemon target.
#
# At most one test per core at a time. Swift Testing otherwise starts every
# test at once, and on a three-core CI runner a resumed timer or a returned
# reply waited behind hundreds of queued tests: a 0.1 s grace fired after
# seconds and a listing idled out between two pages. With one test per pool
# thread, a test that is waiting always has a pool thread to resume on, as long
# as each uses one at a time; @MainActor suites still share the main thread.
# The variable is experimental and read from Swift Testing 6.3 (Xcode 26.4)
# on; an older toolchain ignores it without a word.
TEST_WIDTH ?= $(shell sysctl -n hw.activecpu)

harness:
	SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$(TEST_WIDTH) swift test --package-path "$(PACKAGE_DIR)"
	Scripts/test-music-import.sh

build-sandboxed: harness compile-sandboxed

compile-sandboxed: require-sdk check
	@$(MAKE) --no-print-directory _build-ios-sandboxed

# The browser frontend served by the WebDAV server: React + webpack in WebUI/,
# static files in WebUI/dist. The app target's "Build Web UI" phase runs the
# same script and copies dist/ into Fila.app/WebUI; this refreshes dist/ alone.
webui:
	$(WEBUI_BUILDER)

_build-ios-sandboxed: XCODEBUILD_DERIVED_DATA = $(SANDBOX_DERIVED_DATA)
_build-ios-sandboxed: require-sdk bump-build
	@[ "$(abspath $(SANDBOX_DERIVED_DATA))" != "$(abspath $(DERIVED_DATA))" ] \
		|| { echo "error: SANDBOX_DERIVED_DATA must differ from DERIVED_DATA; both compositions build Fila.app" >&2; exit 1; }
	XCBUILD_LABEL=build-ios-sandboxed python3 Scripts/build-package-inputs.py --products Fila.app build "$(dir $(SANDBOX_APP_BUNDLE))" $(XCODEBUILD) \
		-configuration "$(CONFIGURATION)" \
		-scheme "$(SANDBOX_SCHEME)" \
		-destination "generic/platform=iOS" \
		build
	@python3 "$(EXTRACTED_STRINGS)" --composition sandboxed "$(SANDBOX_DERIVED_DATA)" "$(CONFIGURATION)-iphoneos"

# The simulator exercises the shell through the local backend. The real
# daemon and its privileges are verified on device.
sim: harness bump-build
	XCBUILD_LABEL=build-sim $(SIMULATOR_XCODEBUILD) \
		-configuration Debug \
		-scheme "$(SCHEME)" \
		-destination "generic/platform=iOS Simulator" \
		build
	bash Scripts/verify-simulator.sh "$(SIMULATOR_APP)"
	xcrun simctl install "$(SIMULATOR)" "$(SIMULATOR_APP)"
	xcrun simctl launch "$(SIMULATOR)" "$(APP_BUNDLE_ID)"

# The sandboxed composition, ad-hoc signed with only the standard App Group:
# AltStore, SideStore and Sideloadly re-sign with the user's own certificate
# at install time, and a private entitlement left in the binary makes that
# step fail on their machine with nothing they can act on.
ipa: build-sandboxed
	"$(IPA_PACKAGER)" "$(SANDBOX_APP_BUNDLE)" "$(IPA_OUTPUT)" "$(APP_VERSION)"

_packages-sandboxed:
	"$(IPA_PACKAGER)" "$(SANDBOX_APP_BUNDLE)" "$(IPA_OUTPUT)" "$(APP_VERSION)"

clean:
	rm -rf "$(DERIVED_DATA)" "$(SANDBOX_DERIVED_DATA)"
	rm -rf "$(ROOT_DIR)/build/Packages"
