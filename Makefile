SHELL := /bin/bash
TARGET := $(shell uname -m)-apple-macosx26.0
SDK := $(shell xcrun --sdk macosx --show-sdk-path)
CONFIG ?= release
OUTPUT := build/$(CONFIG)
LIB := target/$(CONFIG)/libzirconia.a
SWIFT := $(wildcard app/*.swift)
SWIFT_FLAGS := -target $(TARGET) -sdk $(SDK) -swift-version 5 -module-cache-path build/ModuleCache -import-objc-header app/Bridge.h
LINK_FLAGS := -lsqlite3 -framework AppKit -framework MetalKit -framework Metal -framework CoreServices -framework WebKit -framework AVKit -framework AVFoundation -framework Quartz -framework PDFKit
export MACOSX_DEPLOYMENT_TARGET = 26.0
ifeq ($(CONFIG),release)
    SWIFT_FLAGS += -O -whole-module-optimization -num-threads 6
    CARGO_FLAGS := --release
else
    SWIFT_FLAGS += -Onone -g -whole-module-optimization -num-threads 4
endif

.PHONY: all check
all: $(LIB) check

$(LIB): $(wildcard src/*.rs) Cargo.lock Cargo.toml
	cargo build --locked --lib $(CARGO_FLAGS)

check:
	cargo fmt --check
	cargo clippy --locked --all-targets -- -D warnings
	swiftc $(SWIFT_FLAGS) -typecheck $(SWIFT)

.PHONY: test
test:
	cargo test --locked
	$(MAKE) core-test CONFIG=debug

.PHONY: core-test
core-test: $(LIB)
	mkdir -p $(OUTPUT)
	swiftc $(SWIFT_FLAGS) app/Core.swift app/Storage.swift app/Projection.swift tests/CoreChecks.swift $(LIB) $(LINK_FLAGS) -o $(OUTPUT)/CoreChecks
	$(OUTPUT)/CoreChecks
