# Fadim.app: the application executable, its resources, and signing.

APP_SRCS := $(wildcard Source/*.m) $(wildcard Plugins/*/*.m) $(wildcard Source/IRC/*.m)
# Files written for Fadim use ARC; Adium's own files manage memory by hand.
APP_ARC_SRCS := $(wildcard Source/IRC/*.m) $(wildcard Plugins/IRC/*.m) $(wildcard Plugins/WebKitMessageView/FD*.m) \
	Source/FDAdiumImportPlugin.m
APP_OBJS := $(patsubst %.m,$(OBJ)/App/%.o,$(APP_SRCS))
APP_BIN  := $(CONTENTS)/MacOS/Fadim
APP_FRAMEWORKS := Adium AIUtilities AutoHyperlinks MMTabBarView
APP_SYSTEM_FRAMEWORKS := Cocoa WebKit Carbon Security SystemConfiguration IOKit QuartzCore \
	Quartz ExceptionHandling CoreAudio AVFoundation Network UserNotifications SecurityInterface \
	UniformTypeIdentifiers

$(OBJ)/App/%.o: %.m | headers
	@mkdir -p $(@D)
	@echo "  CC   $<"
	@$(CC) $(BASEFLAGS) $(if $(filter $<,$(APP_ARC_SRCS)),$(ARCFLAGS),$(MRCFLAGS)) \
		$(APP_IQUOTE) -include Adium.pch -c "$<" -o "$@"

$(APP_BIN): $(APP_OBJS) $(foreach f,$(APP_FRAMEWORKS),$($(f)_BIN))
	@mkdir -p $(@D)
	@echo "  LD   Fadim"
	@$(CC) $(LDFLAGS) -Wl,-rpath,@executable_path/../Frameworks -o $@ $(APP_OBJS) \
		$(foreach f,$(APP_FRAMEWORKS),-framework $(f)) \
		$(foreach f,$(APP_SYSTEM_FRAMEWORKS),-framework $(f))

resources:
	@echo "  RES  Fadim.app"
	@mkdir -p $(RES)
	@build-support/copy-app-resources.sh $(RES)
	@build-support/render-plist.sh Resources/Info.plist $(CONTENTS)/Info.plist Fadim io.github.v0id-user.fadim $(FADIM_VERSION) $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
	@printf 'APPL????' > $(CONTENTS)/PkgInfo

app: frameworks $(APP_BIN) resources sign

# Ad-hoc signing by default; set SIGN_IDENTITY to a Developer ID for distribution.
# The hardened runtime enforces library validation, which compares Team IDs, and
# ad-hoc signatures have none: the app could not load its own frameworks. So the
# runtime flag and a secure timestamp are only added for a real identity.
ifeq ($(SIGN_IDENTITY),-)
SIGN_APP_FLAGS := --timestamp=none
else
SIGN_APP_FLAGS := --timestamp --options runtime
endif

sign: $(APP_BIN) resources
	@echo "  SIGN Fadim.app ($(SIGN_IDENTITY))"
	@xattr -cr $(APP)
	@for fw in $(FWDIR)/*.framework; do codesign --force --sign "$(SIGN_IDENTITY)" $(SIGN_APP_FLAGS) "$$fw" >/dev/null; done
	@codesign --force --sign "$(SIGN_IDENTITY)" $(SIGN_APP_FLAGS) \
		--entitlements Resources/Fadim.entitlements $(APP) >/dev/null
