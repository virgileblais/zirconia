SHELL := /bin/bash
APP_NAME := Zirconia
VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' apps/macOS/Info.plist)
ICON_FILE := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' apps/macOS/Info.plist)
TARGET := $(shell uname -m)-apple-macosx26.0
SDK := $(shell xcrun --sdk macosx --show-sdk-path)
CONFIG ?= release
OUTPUT := build/$(CONFIG)
APP := $(OUTPUT)/$(APP_NAME).app
ARCHIVE := $(OUTPUT)/$(APP_NAME)-$(VERSION).zip
DMG := $(OUTPUT)/$(APP_NAME)-$(VERSION).dmg
EXE := $(APP)/Contents/MacOS/$(APP_NAME)
LIB := target/$(CONFIG)/libzirconia.a
SHARED := $(wildcard packages/*/*.swift)
SWIFT := $(wildcard apps/macOS/*.swift apps/Shared/*.swift)
SWIFT_FLAGS := -target $(TARGET) -sdk $(SDK) -swift-version 5 -module-cache-path build/ModuleCache -package-name Zirconia -I crates/zirconia-engine/include -I $(OUTPUT)/modules
MODULES := $(OUTPUT)/modules
SWIFT_LIBS := $(addprefix $(MODULES)/libZirconia,Editor.a Storage.a Core.a Shared.a)
LINK_FLAGS := $(SWIFT_LIBS) -lsqlite3 -framework AppKit -framework MetalKit -framework Metal -framework CoreServices -framework WebKit -framework AVKit -framework AVFoundation -framework Quartz -framework PDFKit
export MACOSX_DEPLOYMENT_TARGET = 26.0
ifeq ($(CONFIG),release)
    SWIFT_FLAGS += -O -whole-module-optimization -num-threads 6
    CARGO_FLAGS := --release
else
    SWIFT += tests/WindowCapture.swift
    SWIFT_FLAGS += -Onone -g -whole-module-optimization -num-threads 4 -D WINDOW_CAPTURES
    LINK_FLAGS += -framework ScreenCaptureKit
endif

.PHONY: all debug run test test-headless verify bench check
all: $(EXE)

debug:
	$(MAKE) CONFIG=debug all

$(LIB): $(wildcard crates/zirconia-engine/src/*.rs) Cargo.lock Cargo.toml rust-toolchain.toml scripts/cargo.sh crates/zirconia-engine/Cargo.toml
	scripts/cargo.sh build --locked --lib $(CARGO_FLAGS)

# Use the same module boundaries in headless checks and Xcode.
$(MODULES)/libZirconiaShared.a: $(wildcard packages/ZirconiaShared/*.swift)
$(MODULES)/libZirconiaCore.a: $(wildcard packages/ZirconiaCore/*.swift crates/zirconia-engine/include/*) $(MODULES)/libZirconiaShared.a
$(MODULES)/libZirconiaEditor.a: $(wildcard packages/ZirconiaEditor/*.swift) $(MODULES)/libZirconiaCore.a
$(MODULES)/libZirconiaStorage.a: $(wildcard packages/ZirconiaStorage/*.swift) $(MODULES)/libZirconiaCore.a

$(SWIFT_LIBS): $(MODULES)/lib%.a: Makefile
	mkdir -p $(MODULES)
	swiftc $(SWIFT_FLAGS) -parse-as-library -emit-module -emit-module-path $(MODULES)/$*.swiftmodule -module-name $* -emit-library -static packages/$*/*.swift -o $@

build/Zirconia.icns: scripts/Icon.swift Artwork/Zirconia.svg Artwork/Zirconia-Small.svg
	mkdir -p build/Zirconia.iconset
	swift -sdk "$(SDK)" -module-cache-path build/ModuleCache scripts/Icon.swift
	iconutil -c icns build/Zirconia.iconset -o $@

$(EXE): $(LIB) $(SWIFT_LIBS) $(SWIFT) apps/macOS/Info.plist crates/zirconia-engine/include/Bridge.h Makefile build/Zirconia.icns Vendor/Mermaid/mermaid.min.js.gz $(shell find Resources -type f | sed 's/ /\\ /g')
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp apps/macOS/Info.plist "$(APP)/Contents/"
	rsync -a --delete --delete-excluded --exclude=.DS_Store Resources/ "$(APP)/Contents/Resources/"
	gzip -dc Vendor/Mermaid/mermaid.min.js.gz > "$(APP)/Contents/Resources/mermaid.min.js"
	cp build/Zirconia.icns "$(APP)/Contents/Resources/$(ICON_FILE)"
	swiftc $(SWIFT_FLAGS) $(SWIFT) $(LIB) $(LINK_FLAGS) -o "$@"
	codesign --force --sign - "$(APP)"

check: $(SWIFT_LIBS)
	scripts/cargo.sh fmt --check
	xcrun swift-format lint --strict --configuration .swift-format apps/macOS/*.swift apps/iOS/*.swift apps/Shared/*.swift $(SHARED) tests/*.swift tests/Shared/*.swift tests/iOS/*.swift tests/iOSUI/*.swift Project.swift Tuist.swift Workspace.swift
	scripts/cargo.sh clippy --locked --all-targets -- -D warnings
	swiftc $(SWIFT_FLAGS) -typecheck $(SWIFT)

.PHONY: screenshots
screenshots: debug
	bash scripts/test-fixtures.sh build/debug/verification/fixtures
	ditto tests/Notebook build/debug/verification/Notebook
	@touch build/debug/verification/started
	"build/debug/$(APP_NAME).app/Contents/MacOS/$(APP_NAME)" --self-test "$(abspath build/debug)/verification" --glass
	$(call check-result,build/debug/verification)

run: all
	open "$(APP)"

test-headless:
	scripts/cargo.sh test --locked
	$(MAKE) core-test CONFIG=debug

.PHONY: test-views test-sidebar
test-views:
	$(MAKE) view-test CONFIG=debug

test-sidebar:
	$(MAKE) view-test CONFIG=debug VIEW_CHECK_FLAGS=--sidebar-only

.PHONY: test-previews preview-test
test-previews:
	$(MAKE) preview-test CONFIG=debug

# Exercise the real renderers in a background process with no window.
preview-test: $(LIB) $(SWIFT_LIBS)
	mkdir -p $(OUTPUT)/preview-checks
	cp Resources/Model.metal Resources/Diagram.js $(OUTPUT)/preview-checks/
	gzip -dc Vendor/Mermaid/mermaid.min.js.gz > $(OUTPUT)/preview-checks/mermaid.min.js
	@if command -v ffmpeg >/dev/null 2>&1; then \
		for size in 180x320 320x180; do \
			ffmpeg -y -nostdin -v error -f lavfi -i testsrc2=size=$$size:rate=4 -t 1 -an -c:v h264 -pix_fmt yuv420p "$(OUTPUT)/preview-checks/$$size.mp4" || exit 1; \
		done; \
	fi
	swiftc $(SWIFT_FLAGS) $(filter-out apps/macOS/main.swift,$(SWIFT)) tests/PreviewChecks.swift $(LIB) $(LINK_FLAGS) -o $(OUTPUT)/preview-checks/PreviewChecks
	$(OUTPUT)/preview-checks/PreviewChecks

test: test-headless test-views
	$(MAKE) verify CONFIG=debug

# Closing the app early can return a successful process status. Only a
# complete harness run writes a new report with a passing total.
define check-result
	@test "$(1)/checks.txt" -nt "$(1)/started" && grep -Eq '^[0-9]+/[0-9]+ checks passed$$' "$(1)/checks.txt" || \
		{ echo "Zirconia exited before the checks finished" >&2; exit 1; }
endef

verify: all
	bash scripts/test-fixtures.sh $(OUTPUT)/verification/fixtures
	ditto tests/Notebook $(OUTPUT)/verification/Notebook
	@touch $(OUTPUT)/verification/started
	"$(EXE)" --self-test "$(abspath $(OUTPUT))/verification"
	$(call check-result,$(OUTPUT)/verification)

bench:
	scripts/cargo.sh run --release --locked --example benchmark -- 100000

.PHONY: core-test
core-test: $(LIB) $(SWIFT_LIBS)
	mkdir -p $(OUTPUT)
	swiftc $(SWIFT_FLAGS) apps/macOS/VaultWatcher.swift apps/macOS/Theme.swift apps/Shared/*.swift apps/macOS/TaskCheckbox.swift tests/TextKitChecks.swift tests/CoreChecks.swift $(LIB) $(LINK_FLAGS) -o $(OUTPUT)/CoreChecks
	$(OUTPUT)/CoreChecks

# Instantiate real AppKit controls in memory. Do not link the entry point
# that starts the application or gives it input focus.
.PHONY: view-test
view-test: $(LIB) $(SWIFT_LIBS)
	mkdir -p $(OUTPUT)
	swiftc $(SWIFT_FLAGS) $(filter-out apps/macOS/main.swift,$(SWIFT)) tests/ViewChecks.swift tests/FileTreeChecks.swift $(LIB) $(LINK_FLAGS) -o $(OUTPUT)/ViewChecks
	$(OUTPUT)/ViewChecks $(VIEW_CHECK_FLAGS)

.PHONY: stress
stress: all
	"$(EXE)" --stress-test "$(abspath $(OUTPUT))/verification"

build/Installer.tiff: scripts/Installer.swift
	mkdir -p build
	swift -sdk "$(SDK)" -module-cache-path build/ModuleCache "$<" "$@"

build/dmg-tools/.installed: scripts/dmg-requirements.txt
	/usr/bin/python3 -I -m pip install --disable-pip-version-check --no-cache-dir --no-compile \
		--only-binary=:all: --require-hashes --upgrade --target build/dmg-tools -r "$<"
	touch "$@"

.PHONY: package
package: all build/Installer.tiff build/dmg-tools/.installed
	plutil -lint "$(APP)/Contents/Info.plist"
	@grep -Fqx 'version = "$(VERSION)"' crates/zirconia-engine/Cargo.toml || { echo "Cargo and app versions differ" >&2; exit 1; }
	@test ! -e "$(APP)/Contents/Resources/Fieldbook"
	codesign --verify --deep --strict --verbose=2 "$(APP)"
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" "$(ARCHIVE)"
	unzip -tq "$(ARCHIVE)"
	@unzip -p "$(ARCHIVE)" "$(APP_NAME).app/Contents/Info.plist" | plutil -extract CFBundleShortVersionString raw -o - - | grep -Fqx "$(VERSION)"
	cd "$(OUTPUT)" && shasum -a 256 "$(notdir $(ARCHIVE))" > "$(notdir $(ARCHIVE)).sha256"
	cp -p "$(ARCHIVE)" "$(OUTPUT)/$(APP_NAME).zip"
	PYTHONPATH="$(abspath build/dmg-tools)" /usr/bin/python3 -sB scripts/package-dmg.py "$(APP)" "$(DMG)" build/Installer.tiff
	cd "$(OUTPUT)" && shasum -a 256 "$(notdir $(DMG))" > "$(notdir $(DMG)).sha256"
	cp -p "$(DMG)" "$(OUTPUT)/$(APP_NAME).dmg"

.PHONY: workspace xcode-mac
workspace:
	scripts/tuist.sh generate --no-open

xcode-mac: workspace
	xcodebuild -workspace Zirconia.xcworkspace -scheme ZirconiaMac -configuration Debug \
		-destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath build/DerivedData build

.PHONY: test-shared
test-shared: workspace
	xcodebuild -workspace Zirconia.xcworkspace -scheme SharedTests -configuration Debug \
		-destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath build/DerivedData test

# Override with a UDID, e.g. IOS_DESTINATION='platform=iOS Simulator,id=...'.
IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 17
.PHONY: test-shared-ios
test-shared-ios: workspace
	xcodebuild -workspace Zirconia.xcworkspace -scheme SharedTests -configuration Debug \
		-destination '$(IOS_DESTINATION)' -derivedDataPath build/DerivedData test

.PHONY: bench-ios
bench-ios: workspace
	xcodebuild -workspace Zirconia.xcworkspace -scheme SharedTests -configuration Release \
		-destination '$(IOS_DESTINATION)' -derivedDataPath build/DerivedData \
		SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) ZIRCONIA_STRESS' \
		-parallel-testing-enabled NO -only-testing:ZirconiaSharedTests/ScaleTests test

IOS_CONFIGURATION ?= Debug
IOS_XCODE := xcodebuild -workspace Zirconia.xcworkspace -scheme ZirconiaIOS -derivedDataPath build/DerivedData
.PHONY: ios ios-device
ios: workspace
	$(IOS_XCODE) -configuration $(IOS_CONFIGURATION) -destination '$(IOS_DESTINATION)' build

# Compile the device slice without requiring a local signing identity.
ios-device: workspace
	$(IOS_XCODE) -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

.PHONY: test-ios
test-ios: workspace
	xcodebuild -workspace Zirconia.xcworkspace -scheme MobileTests -configuration Debug \
		-destination '$(IOS_DESTINATION)' -derivedDataPath build/DerivedData \
		-parallel-testing-enabled NO $(IOS_TEST_FILTER) test
