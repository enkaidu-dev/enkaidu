# Makefile for enkaidu — translated from ops.yml
# Variables use conditional assignment (?=) so they can be overridden:
#   make build-release APP=myapp BUILD_FLAGS=-Dfoo

APP ?= enkaidu
BUILD_FLAGS ?= -Dsocket_connect_fix_quiet
SHARDS ?= shards
CRYSTAL ?= crystal
INSTALL_DIR ?= $(HOME)/bin
environment ?= dev

.DEFAULT_GOAL := help

.PHONY: help deps w build-webui build-debug build-release test test-split \
        lint format clean wipe run-debug run-release just-run-debug jrun \
        just-run-release jrr install install-debug

# Show available targets (mirrors `ops` action list)
help:
	@echo "Available targets:"
	@echo "  help                   Show this help message"
	@echo "  deps                   Bootstrap dependencies (shards + ameba + webui npm)"
	@echo "  dirs                   Ensure output directories exist"
	@echo "  w                      Forward to build-webui (ops 'w: webui' forward)"
	@echo "  build-webui, bwui      Build the Svelte-based web UI"
	@echo "  build-debug, build     Build for development (debugging)"
	@echo "                         e.g. make build-debug BUILD_FLAGS=\"-Dfoo\""
	@echo "  build-release          Build for release"
	@echo "  test                   Run all tests"
	@echo "  test-split             Run tests in smaller batches (mirrors CI, avoids OOM)"
	@echo "  lint                   Run Crystal source linter (ameba)"
	@echo "  format                 Format Crystal sources"
	@echo "  clean                  Clear prior builds"
	@echo "  wipe                   Clear build caches and prior builds"
	@echo "  run-debug              Build and run the debug build"
	@echo "  run-release            Build and run the release build"
	@echo "  just-run-debug, jrun   Just run the debug build (jrun)"
	@echo "  just-run-release, jrr  Just run the release build (jrr)"
	@echo "  install                Build release and install into INSTALL_DIR ($(INSTALL_DIR))"
	@echo "  install-debug          Build debug and install into INSTALL_DIR ($(INSTALL_DIR))"

# Support loading encrypted environment vars using `ejson` for commands
# that need API keys
define load_secrets
	if [ -f "config/$(environment)/secrets.ejson" ]; then \
		eval "$$(ejson d config/$(environment)/secrets.ejson | jq -r '.environment | to_entries[] | "export \(.key)=\(.value | @sh)"')"; \
		fi
endef

# Bootstrap dependencies (ops custom deps; useful where `ops` is unavailable)
deps:
	$(SHARDS) check || ($(SHARDS) install && \
	  mkdir -p bin && \
	  cp lib/ameba/bin/ameba.cr bin && \
	  $(CRYSTAL) build -o bin/ameba bin/ameba.cr) && \
	cd webui && npm i && cd ..

# Create output directories (ops 'before' hook: mkdir -p bin/release bin/debug)
dirs:
	mkdir -p bin/release bin/debug

# Build the Svelte-based web UI
build-webui bwui:
	cd webui && rm -rf dist && npm run build && cd ..

# Build for development (debugging)
build-debug build: dirs
	SHARDS_BIN_PATH=bin/debug $(SHARDS) build $(BUILD_FLAGS) $(APP) --debug

# Build for release (web UI must be built first so it can be baked in)
build-release: build-webui dirs
	SHARDS_BIN_PATH=bin/release $(SHARDS) --production build $(BUILD_FLAGS) $(APP) --release

# Run all tests
test:
	$(CRYSTAL) spec -Dtest --order=random $(ARGS)

# Run tests in smaller batches to avoid OOM (mirrors the Linux CI job)
test-split:
	$(CRYSTAL) spec -Dtest --order=random spec/app spec/unit/sucre
	$(CRYSTAL) spec -Dtest --order=random spec/unit/tools
	$(CRYSTAL) spec -Dtest --order=random spec/unit/llm
	$(CRYSTAL) spec -Dtest --order=random spec/unit/enkaidu/config* spec/unit/enkaidu/conditional* spec/unit/enkaidu/interrupt* spec/unit/enkaidu/tools
	$(CRYSTAL) spec -Dtest --order=random spec/unit/enkaidu/session_[a-f]*
	$(CRYSTAL) spec -Dtest --order=random spec/unit/enkaidu/session_[g-z]*

# Run Crystal source linter (ameba)
lint:
	bin/ameba src/ $(ARGS)

# Format Crystal sources
format:
	$(CRYSTAL) tool format src/ $(ARGS)

# Clear prior builds
clean:
	rm -rf bin/debug/* && rm -rf bin/release/* && rm -rf webui/dist

# Clear build caches and prior builds
wipe: clean
	$(CRYSTAL) clear_cache

# Build and run the debug build.
run-debug: build-debug
	@$(load_secrets); bin/debug/$(APP) $(ARGS)

# Build and run the release build (secrets via environment / optional .env)
run-release: build-release
	@$(load_secrets); bin/release/$(APP) $(ARGS)

# Just run the debug build; assume build-debug was run already
just-run-debug jrun:
	@$(load_secrets); bin/debug/$(APP) $(ARGS)

# Just run the release build; assume build-release was run already
just-run-release jrr:
	@$(load_secrets); bin/release/$(APP) $(ARGS)

# Build a release and copy it into INSTALL_DIR with the version appended
install: build-release
	BRANCH=$$(git branch --show-current); \
	[ "$$BRANCH" = "main" ] || echo 1>&2 "WARNING: not on 'main' branch."; \
	VERSION=$$(grep -E '^version:' shard.yml | awk '{print $$2}'); \
	if [ -e "$(INSTALL_DIR)" ]; then \
	  cp bin/release/$(APP) "$(INSTALL_DIR)/$(APP)-$${VERSION}"; \
	else \
	  echo 1>&2 "The directory '$(INSTALL_DIR)' does not exist."; \
	  exit 1; \
	fi

# Build a debug version and copy it into INSTALL_DIR with the version appended
install-debug: build-webui
	BRANCH=$$(git branch --show-current); \
	[ "$$BRANCH" = "main" ] || echo 1>&2 "WARNING: not on 'main' branch."; \
	VERSION=$$(grep -E '^version:' shard.yml | awk '{print $$2}'); \
	if [ -e "$(INSTALL_DIR)" ]; then \
	  SHARDS_BIN_PATH=bin/debug $(SHARDS) build $(BUILD_FLAGS) -Dbake_webui_dist $(APP) --debug; \
	  cp bin/debug/$(APP) "$(INSTALL_DIR)/$(APP)-dbg-$${VERSION}"; \
	  cp bin/debug/$(APP).dwarf "$(INSTALL_DIR)/$(APP)-dbg-$${VERSION}.dwarf"; \
	  SHARDS_BIN_PATH=bin/debug $(SHARDS) build $(BUILD_FLAGS) $(APP) --debug; \
	else \
	  echo 1>&2 "The directory '$(INSTALL_DIR)' does not exist."; \
	  exit 1; \
	fi
