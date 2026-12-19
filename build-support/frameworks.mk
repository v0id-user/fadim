# Embedded frameworks: AutoHyperlinks, MMTabBarView, AIUtilities and Adium.
#
# FRAMEWORK builds one framework bundle into Fadim.app/Contents/Frameworks.
#   $(1) name           $(2) sources (.m/.c)       $(3) prefix header or empty
#   $(4) extra cflags   $(5) link flags            $(6) memory model (MRCFLAGS/ARCFLAGS)
#   $(7) Info.plist     $(8) resource directory or empty
#   $(9) frameworks it links against (names)

define FRAMEWORK
$(1)_FW   := $(FWDIR)/$(1).framework
$(1)_BIN  := $(FWDIR)/$(1).framework/Versions/A/$(1)
$(1)_OBJS := $(patsubst %,$(OBJ)/$(1)/%.o,$(basename $(2)))

$(OBJ)/$(1)/%.o: %.m | headers
	@mkdir -p $$(@D)
	@echo "  CC   $$<"
	@$(CC) $(BASEFLAGS) $(6) $(4) $(if $(3),-include $(3)) -c "$$<" -o "$$@"

$(OBJ)/$(1)/%.o: %.c | headers
	@mkdir -p $$(@D)
	@echo "  CC   $$<"
	@$(CC) $(BASEFLAGS) $(4) -c "$$<" -o "$$@"

$$($(1)_BIN): $$($(1)_OBJS) $(foreach d,$(9),$$($(d)_BIN))
	@mkdir -p $$(@D)/Resources
	@echo "  LD   $(1).framework"
	@$(CC) $(LDFLAGS) -dynamiclib -install_name @rpath/$(1).framework/Versions/A/$(1) \
		-compatibility_version 1 -current_version 1 \
		-Wl,-rpath,@loader_path/../../.. \
		-o "$$@" $$($(1)_OBJS) $(foreach d,$(9),-framework $(d)) $(5)
	@ln -sfh A $(FWDIR)/$(1).framework/Versions/Current
	@ln -sfh Versions/Current/$(1) $(FWDIR)/$(1).framework/$(1)
	@ln -sfh Versions/Current/Resources $(FWDIR)/$(1).framework/Resources
	@$(if $(8),build-support/copy-resources.sh "$(8)" $(FWDIR)/$(1).framework/Versions/A/Resources)
	@build-support/render-plist.sh $(7) $(FWDIR)/$(1).framework/Versions/A/Resources/Info.plist $(1) io.github.v0id-user.fadim.$(1)

frameworks: $$($(1)_BIN)
endef

# ---- AutoHyperlinks (BSD) -------------------------------------------------
AH_DIR := Frameworks/AutoHyperlinks
$(OBJ)/gen/AHLinkLexer.c: $(AH_DIR)/Source/AHLinkLexer.l
	@mkdir -p $(@D)
	@echo "  LEX  $<"
	@flex -o $@ $<
AutoHyperlinks_SRCS := $(AH_DIR)/Source/AHHyperlinkScanner.m $(AH_DIR)/Source/AHMarkedHyperlink.m $(OBJ)/gen/AHLinkLexer.c
$(eval $(call FRAMEWORK,AutoHyperlinks,$(AutoHyperlinks_SRCS),$(AH_DIR)/AutoHyperlinks.framework_Prefix.pch,-I$(AH_DIR)/Source -Wno-unused-function -Wno-sign-compare,-framework Cocoa,$(MRCFLAGS),$(AH_DIR)/Resources/Info.plist,,))
# The generated lexer lives under $(OBJ) itself, so it needs its own rule. It is C, so it has no use for
# Objective-C's exception flag.
$(OBJ)/AutoHyperlinks/$(OBJ)/gen/AHLinkLexer.o: $(OBJ)/gen/AHLinkLexer.c | headers
	@mkdir -p $(@D)
	@echo "  CC   $<"
	@$(CC) $(filter-out -fobjc-exceptions,$(BASEFLAGS)) -I$(AH_DIR)/Source -Wno-unused-function -Wno-sign-compare -Wno-unneeded-internal-declaration -c $< -o $@

# ---- MMTabBarView (BSD) ---------------------------------------------------
MM_DIR := Frameworks/MMTabBarView
MMTabBarView_SRCS := $(wildcard $(MM_DIR)/Source/*.m $(MM_DIR)/Source/Styles/*.m $(MM_DIR)/Source/Styles/*/*.m)
$(eval $(call FRAMEWORK,MMTabBarView,$(MMTabBarView_SRCS),$(MM_DIR)/Source/MMTabBarView-Prefix.pch,-I$(MM_DIR)/Source,-framework Cocoa -framework QuartzCore,$(ARCFLAGS),$(MM_DIR)/Resources/Info.plist,$(MM_DIR)/Resources,))

# ---- AIUtilities ------------------------------------------------------------
AIU_DIR := Frameworks/AIUtilities
AIUtilities_SRCS := $(wildcard $(AIU_DIR)/Source/*.m) $(AIU_DIR)/AdiumApplescriptRunner/AdiumApplescriptRunner.m
$(eval $(call FRAMEWORK,AIUtilities,$(AIUtilities_SRCS),$(AIU_DIR)/AIUtilities.framework_Prefix.pch,,-framework Cocoa -framework Carbon -framework IOKit -framework Security -framework SystemConfiguration -framework AudioToolbox -framework AudioUnit -framework Quartz,$(MRCFLAGS),$(AIU_DIR)/Resources/Info.plist,$(AIU_DIR)/Resources,))

# ---- Adium (the core framework every part of the application links) --------
ADIUMFW_DIR := Frameworks/Adium
APP_SRC_DIRS := Source Source/IRC $(ADIUMFW_DIR)/Source $(AIU_DIR)/Source $(patsubst %/,%,$(sort $(dir $(wildcard Plugins/*/*.m))))
APP_IQUOTE := $(foreach d,$(APP_SRC_DIRS),-iquote $(d))
Adium_SRCS := $(filter-out %/AILocalizationControl.m,$(wildcard $(ADIUMFW_DIR)/Source/*.m))
$(eval $(call FRAMEWORK,Adium,$(Adium_SRCS),Adium.pch,-I$(ADIUMFW_DIR)/Source $(APP_IQUOTE),-framework Cocoa -framework Carbon -framework WebKit -framework Security,$(MRCFLAGS),build-support/Framework-Info.plist,$(ADIUMFW_DIR)/Resources,AIUtilities AutoHyperlinks MMTabBarView))

# ---- Public headers, staged as <Name/Header.h> ------------------------------
headers:
	@build-support/stage-headers.sh $(INC)/AutoHyperlinks $(AH_DIR)/Source
	@build-support/stage-headers.sh $(INC)/MMTabBarView $(MM_DIR)/Source $(MM_DIR)/Source/Styles $(MM_DIR)/Source/Styles/MojaveTabStyle $(MM_DIR)/Source/Styles/SafariTabStyle $(MM_DIR)/Source/Styles/YosemiteTabStyle
	@build-support/stage-headers.sh $(INC)/AIUtilities $(AIU_DIR)/Source $(AIU_DIR)/AdiumApplescriptRunner
	@build-support/stage-headers.sh $(INC)/Adium $(ADIUMFW_DIR)/Source
