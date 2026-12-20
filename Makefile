# Fadim build.
#
# Builds Fadim.app with nothing but clang and the macOS SDK, so the Xcode
# Command Line Tools are enough; a full Xcode works the same way.
#
#   make               debug build of build/Debug/Fadim.app (native architecture)
#   make release       optimized universal (arm64 + x86_64) build in build/Release
#   make run           build and launch the debug app
#   make test          unit and integration tests (see tests/README.md)
#   make icon          redraw Fadim's icon into Resources/ (see build-support/fadim-icon.m)
#   make clean         remove build/
#
# Variables: CONFIG=Debug|Release, ARCHS="arm64 x86_64", SIGN_IDENTITY=-

CONFIG        ?= Debug
SDK           := $(shell xcrun --sdk macosx --show-sdk-path)
CC            := $(shell xcrun --sdk macosx -f clang)
NATIVE_ARCH   := $(shell uname -m)
ifeq ($(CONFIG),Release)
ARCHS         ?= arm64 x86_64
OPT           := -Os -DNDEBUG
else
ARCHS         ?= $(NATIVE_ARCH)
OPT           := -O0 -DDEBUG_BUILD -DDEBUG
endif
DEPLOYMENT_TARGET := 14.0
SIGN_IDENTITY ?= -

FADIM_VERSION := 1.0

BUILD   := build/$(CONFIG)
OBJ     := $(BUILD)/obj
INC     := $(BUILD)/include
APP     := $(BUILD)/Fadim.app
CONTENTS:= $(APP)/Contents
FWDIR   := $(CONTENTS)/Frameworks
RES     := $(CONTENTS)/Resources

ARCHFLAGS := $(foreach a,$(ARCHS),-arch $(a))
BASEFLAGS := $(ARCHFLAGS) -isysroot $(SDK) -mmacosx-version-min=$(DEPLOYMENT_TARGET) \
	-g $(OPT) -fobjc-exceptions -fvisibility=default -fno-common \
	-Wall -Wno-deprecated-declarations -Wno-unused-variable -Wno-unused-function \
	-Wno-unused-but-set-variable -Wno-objc-property-no-attribute -Wno-shorten-64-to-32 \
	-Wno-incompatible-pointer-types-discards-qualifiers -Wno-format-security \
	-Wno-deprecated-objc-isa-usage -Wno-objc-designated-initializers \
	-Werror=implicit-function-declaration -Werror=return-type \
	-Werror=objc-method-access -Werror=incompatible-pointer-types \
	-I$(INC) -F$(FWDIR) -MMD -MP
# Adium's code manages memory by hand; files written for Fadim use ARC
# (listed in ARC_SOURCES) and get -fobjc-arc instead.
MRCFLAGS := -fno-objc-arc
ARCFLAGS := -fobjc-arc -fobjc-arc-exceptions

LDFLAGS := $(ARCHFLAGS) -isysroot $(SDK) -mmacosx-version-min=$(DEPLOYMENT_TARGET) \
	-F$(FWDIR) -Wl,-headerpad_max_install_names -Wl,-dead_strip_dylibs

.PHONY: all debug release run test clean headers app frameworks resources sign icon

all: app

release:
	$(MAKE) CONFIG=Release app

include build-support/frameworks.mk
include build-support/app.mk
include build-support/tests.mk
include build-support/icon.mk

# Quits only this build's copy, never a Fadim installed elsewhere.
run: app
	@pkill -f '^$(abspath $(APP))/Contents/MacOS/Fadim' 2>/dev/null || true
	open $(APP)

clean:
	rm -rf build

-include $(shell find $(OBJ) -name '*.d' 2>/dev/null)
