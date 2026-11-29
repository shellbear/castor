# Task front-door. `make install` builds the release app and puts the launcher +
# app bundle on your PATH (Homebrew prefix when available, /usr/local otherwise).
PREFIX ?= $(shell brew --prefix 2>/dev/null || echo /usr/local)
BINDIR  = $(PREFIX)/bin
BUILD_DIR := build
APP := $(BUILD_DIR)/Build/Products/Debug/Castor.app

.PHONY: project build test run app universal ffmpeg dist install uninstall release clean

project: project.yml
	xcodegen generate

build: project
	xcodebuild -project Castor.xcodeproj -scheme Castor -configuration Debug \
		-derivedDataPath $(BUILD_DIR) build

# The engine's tests, then the app's (AppState, without launching the app).
test: project
	swift test --package-path Packages/CastorEngine
	xcodebuild -project Castor.xcodeproj -scheme Castor -configuration Debug \
		-derivedDataPath $(BUILD_DIR) -quiet test
	@echo "app tests passed"

run: build
	open $(APP)

# Release build in build/release: Castor.app with the `castor` launcher next
# to it. Keep the two together; the launcher opens the sibling bundle.
app:
	./scripts/package-app.sh

universal:
	./scripts/package-app.sh --universal

# Castor's own LGPL ffmpeg, as release builds carry it (build/ffmpeg/bin).
ffmpeg:
	./scripts/build-ffmpeg.sh

# Exactly what a release publishes: universal app with ffmpeg inside, plus
# the per-architecture archives. Needs nasm for the Intel half.
dist:
	./scripts/package-app.sh --universal --with-ffmpeg
	./scripts/archive-release.sh v$$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | tr -d '" ')

install: app
	install -d "$(BINDIR)"
	install $(BUILD_DIR)/release/castor "$(BINDIR)/castor"
	rm -rf "$(BINDIR)/Castor.app"
	cp -R $(BUILD_DIR)/release/Castor.app "$(BINDIR)/Castor.app"
	@echo "installed $(BINDIR)/castor"

uninstall:
	rm -f "$(BINDIR)/castor"
	rm -rf "$(BINDIR)/Castor.app"

# Push main and wait for CI, tag the version in project.yml, wait for CI to
# publish the GitHub release, then update the Homebrew tap. Bump the version
# and CHANGELOG first.
release:
	./scripts/release.sh

clean:
	rm -rf $(BUILD_DIR) Castor.xcodeproj
