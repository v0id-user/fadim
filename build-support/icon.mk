# Fadim's icon. It is drawn from paths by build-support/fadim-icon.m; the results are kept in
# Resources/, so a build does not draw it. Run `make icon` after changing the drawing.

ICON_TOOL := build/tools/fadim-icon
ICON_OUT  := build/icon

$(ICON_TOOL): build-support/fadim-icon.m
	@mkdir -p $(@D)
	@echo "  CC   fadim-icon"
	@$(CC) -isysroot $(SDK) -mmacosx-version-min=$(DEPLOYMENT_TARGET) -fobjc-arc -Wall -Wextra -O1 \
		-framework AppKit $< -o $@

icon: $(ICON_TOOL)
	@rm -rf $(ICON_OUT)
	@$(ICON_TOOL) $(ICON_OUT)
	@iconutil -c icns $(ICON_OUT)/Fadim.iconset -o Resources/Fadim.icns
	@mkdir -p "Resources/Dock Icons/Fadim.AdiumIcon"
	@cp $(ICON_OUT)/Fadim.AdiumIcon/*.png "Resources/Dock Icons/Fadim.AdiumIcon/"
	@cp $(ICON_OUT)/Awake_192.png $(ICON_OUT)/Awake_192@2x.png $(ICON_OUT)/Flap_192.png $(ICON_OUT)/Flap_192@2x.png Resources/
	@echo "  ICON Resources/Fadim.icns, Resources/Dock Icons/Fadim.AdiumIcon, About box images"
