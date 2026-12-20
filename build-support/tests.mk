# Tests.
#
#   make test          unit tests, then the integration tests
#   make unit-test     protocol, formatting and parsing tests (no network, no UI)
#   make irc-test      Fadim.app against IRC servers on 127.0.0.1 (see tests/README.md)

TEST_DIR   := $(BUILD)/tests
UNIT_SRCS  := $(wildcard tests/unit/*.m) tests/support/FDTest.m $(wildcard Source/IRC/*.m) Source/FDLogRetention.m
# Adium code the tests cover; it is built without ARC, like in the app.
UNIT_MRC_SRCS := $(AIU_DIR)/Source/AIBidiAdditions.m
UNIT_BIN   := $(TEST_DIR)/unit-tests
PROBE      := $(TEST_DIR)/FDUIProbe.dylib

.PHONY: unit-test irc-test

TEST_CFLAGS := $(ARCHFLAGS) -isysroot $(SDK) -mmacosx-version-min=$(DEPLOYMENT_TARGET) -g -O0 \
	-Wall -Wno-nonnull -Werror=objc-method-access -ISource/IRC -ISource -Itests/support -I$(AIU_DIR)/Source

$(TEST_DIR)/mrc.o: $(UNIT_MRC_SRCS)
	@mkdir -p $(@D)
	@$(CC) $(TEST_CFLAGS) -fno-objc-arc -include Foundation/Foundation.h -c $< -o $@

$(UNIT_BIN): $(UNIT_SRCS) $(TEST_DIR)/mrc.o $(wildcard Source/IRC/*.h) Source/FDLogRetention.h tests/support/FDTest.h
	@mkdir -p $(@D)
	@echo "  LD   unit-tests"
	@$(CC) $(TEST_CFLAGS) -fobjc-arc -framework Cocoa -framework Network -framework Security \
		-o $@ $(UNIT_SRCS) $(TEST_DIR)/mrc.o

$(PROBE): tests/support/FDUIProbe.m
	@mkdir -p $(@D)
	@echo "  LD   FDUIProbe.dylib"
	@$(CC) $(ARCHFLAGS) -isysroot $(SDK) -mmacosx-version-min=$(DEPLOYMENT_TARGET) -fobjc-arc \
		-dynamiclib -framework Cocoa -framework WebKit -framework Security -framework UniformTypeIdentifiers -o $@ $<

unit-test: $(UNIT_BIN)
	@$(UNIT_BIN)

irc-test: app $(PROBE)
	@tests/integration/run.sh $(APP) $(abspath $(PROBE)) $(abspath $(TEST_DIR))/irc

test: unit-test irc-test
