# Builds with swiftc directly (works even when SwiftPM / Command Line Tools are broken).
SWIFTC      ?= swiftc
BUILD       := build
TARGET      := arm64-apple-macos14.0
CORE_SRC    := $(wildcard Sources/KPortCore/*.swift)
APP_SRC     := $(shell find Sources/KPORT -name '*.swift')
TEST_SRC    := $(wildcard Tests/KPortCoreTests/*.swift)
STALE_MAP   := /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
# Work around CLT installs that ship a stale module.modulemap next to bridging.modulemap.
VFS_FLAGS   := $(shell if [ -f $(STALE_MAP) ] && [ -f $(dir $(STALE_MAP))bridging.modulemap ]; then \
                 echo "-vfsoverlay $(BUILD)/clt-fix.yaml -Xcc -ivfsoverlay -Xcc $(BUILD)/clt-fix.yaml"; fi)
FLAGS       := -target $(TARGET) $(VFS_FLAGS) -module-cache-path $(BUILD)/ModuleCache
APP         := $(BUILD)/KPORT.app

.PHONY: all core app bundle test run clean install

all: bundle

$(BUILD)/clt-fix.yaml:
	@mkdir -p $(BUILD)
	@: > $(BUILD)/empty.modulemap
	@printf '{"version":0,"case-sensitive":"false","roots":[{"type":"file","name":"%s","external-contents":"%s"}]}' \
	  "$(STALE_MAP)" "$(abspath $(BUILD))/empty.modulemap" > $@

$(BUILD)/libKPortCore.a: $(CORE_SRC) $(BUILD)/clt-fix.yaml
	$(SWIFTC) $(FLAGS) -O -parse-as-library -emit-library -static -emit-module -module-name KPortCore \
	  -emit-module-path $(BUILD)/KPortCore.swiftmodule -o $@ $(CORE_SRC)

core: $(BUILD)/libKPortCore.a

$(BUILD)/KPORT: $(APP_SRC) $(BUILD)/libKPortCore.a
	$(SWIFTC) $(FLAGS) -O -parse-as-library -module-name KPORT -I $(BUILD) -L $(BUILD) -lKPortCore \
	  -o $@ $(APP_SRC)

app: $(BUILD)/KPORT

bundle: $(BUILD)/KPORT
	./scripts/bundle.sh $(BUILD)/KPORT $(APP)

$(BUILD)/kport-tests: $(TEST_SRC) $(CORE_SRC) $(BUILD)/clt-fix.yaml
	$(SWIFTC) $(FLAGS) -Onone -module-name KPortTests -o $@ $(CORE_SRC) $(TEST_SRC)

test: $(BUILD)/kport-tests
	./$(BUILD)/kport-tests

run: bundle
	open $(APP)

install: bundle
	rm -rf /Applications/KPORT.app && cp -R $(APP) /Applications/KPORT.app

clean:
	rm -rf $(BUILD)
