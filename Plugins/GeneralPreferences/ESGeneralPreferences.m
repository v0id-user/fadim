/* 
 * Adium is the legal property of its developers, whose names are listed in the copyright file included
 * with this source distribution.
 * 
 * This program is free software; you can redistribute it and/or modify it under the terms of the GNU
 * General Public License as published by the Free Software Foundation; either version 2 of the License,
 * or (at your option) any later version.
 * 
 * This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
 * the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General
 * Public License for more details.
 * 
 * You should have received a copy of the GNU General Public License along with this program; if not,
 * write to the Free Software Foundation, Inc., 59 Temple Place - Suite 330, Boston, MA  02111-1307, USA.
 */

#import <Adium/AIContentControllerProtocol.h>
#import <Adium/AIInterfaceControllerProtocol.h>
#import "AISoundController.h"
#import "AIHotKeyRecorderField.h"
#import "SGKeyCombo.h"
#import "ESGeneralPreferences.h"
#import "ESGeneralPreferencesPlugin.h"
#import "SGHotKeyCenter.h"
#import "SGHotKey.h"
#import "SGHotKey.h"
#import "AIMessageWindowController.h"
#import <Adium/AIServiceIcons.h>
#import <Adium/AIStatusIcons.h>
#import <AIUtilities/AIColorAdditions.h>
#import <AIUtilities/AIFontAdditions.h>
#import <AIUtilities/AIImageAdditions.h>
#import <AIUtilities/AIMenuAdditions.h>
#import <AIUtilities/AIPopUpButtonAdditions.h>
#import "AILogByAccountWindowController.h"
#import "AILoggerPlugin.h"

#define	PREF_GROUP_DUAL_WINDOW_INTERFACE	@"Dual Window Interface"
#define KEY_TABBAR_POSITION					@"Tab Bar Position"

@interface ESGeneralPreferences ()
- (NSMenu *)tabChangeKeysMenu;
- (NSMenu *)sendKeysMenu;
- (NSMenu *)tabPositionMenu;
- (void)sheetDidEnd:(NSWindow *)sheet returnCode:(NSInteger)returnCode contextInfo:(void *)contextInfo;
- (void)removeUpdateControls;
- (void)replaceSecureChatLoggingWithLogRetention;
- (IBAction)changeLogRetention:(id)sender;
@end

@implementation ESGeneralPreferences

@synthesize shortcutRecorder;

// This comes from http://wafflesoftware.net/shortcut/

+ (NSSet *)keyPathsForValuesAffectingChatHistoryDisplayActive
{
	return [NSSet setWithObjects:@"adium.preferenceController.Logging.Enable Logging",
			@"adium.preferenceController.Message Context Display.Display Message Context",
			nil];
}

//Preference pane properties
- (NSString *)paneIdentifier
{
	return @"General";
}
- (NSString *)paneName{	
    return AILocalizedString(@"General","General preferences label");
}
- (NSString *)nibName{
    return @"GeneralPreferences";
}
- (NSImage *)paneIcon
{
	return [NSImage imageNamed:@"pref-general" forClass:[self class]];
}

//Configure the preference view
- (void)viewDidLoad
{
	BOOL			sendOnEnter, sendOnReturn;

	//Interface
    [checkBox_messagesInTabs setState:[[adium.preferenceController preferenceForKey:KEY_TABBED_CHATTING
																				group:PREF_GROUP_INTERFACE] boolValue]];
	[checkBox_arrangeByGroup setState:[[adium.preferenceController preferenceForKey:KEY_GROUP_CHATS_BY_GROUP
																				group:PREF_GROUP_INTERFACE] boolValue]];
	
	[self removeUpdateControls];
	[self replaceSecureChatLoggingWithLogRetention];

	//Chat Cycling
	[popUp_tabKeys setMenu:[self tabChangeKeysMenu]];
	[popUp_tabKeys selectItemWithTag:[[adium.preferenceController preferenceForKey:KEY_TAB_SWITCH_KEYS
																			 group:PREF_GROUP_CHAT_CYCLING] intValue]];

	//General
	sendOnEnter = [[adium.preferenceController preferenceForKey:SEND_ON_ENTER
															group:PREF_GROUP_GENERAL] boolValue];
	sendOnReturn = [[adium.preferenceController preferenceForKey:SEND_ON_RETURN
															group:PREF_GROUP_GENERAL] boolValue];
	[popUp_sendKeys setMenu:[self sendKeysMenu]];
	
	if (sendOnEnter && sendOnReturn) {
		[popUp_sendKeys selectItemWithTag:AISendOnBoth];
	} else if (sendOnEnter) {
		[popUp_sendKeys selectItemWithTag:AISendOnEnter];			
	} else if (sendOnReturn) {
		[popUp_sendKeys selectItemWithTag:AISendOnReturn];
	}

	[popUp_tabPositionMenu setMenu:[self tabPositionMenu]];
	[popUp_tabPositionMenu selectItemWithTag:[[adium.preferenceController preferenceForKey:KEY_TABBAR_POSITION
																								 group:PREF_GROUP_DUAL_WINDOW_INTERFACE] intValue]];

    self.shortcutRecorder = [[[AIHotKeyRecorderField alloc] initWithFrame:placeholder_shortcutRecorder.frame] autorelease];
    shortcutRecorder.delegate = self;
    [[placeholder_shortcutRecorder superview] addSubview:shortcutRecorder];

	//Global hotkey
	TISInputSourceRef currentLayout = TISCopyCurrentKeyboardLayoutInputSource();
	
	if (TISGetInputSourceProperty(currentLayout, kTISPropertyUnicodeKeyLayoutData)) {
		SGKeyCombo *keyCombo = [[[SGKeyCombo alloc] initWithPlistRepresentation:[adium.preferenceController preferenceForKey:KEY_GENERAL_HOTKEY
																														 group:PREF_GROUP_GENERAL]] autorelease];
		[shortcutRecorder setKeyCombo:keyCombo];
		
		[label_shortcutRecorder setLocalizedString:AILocalizedString(@"When pressed, this key combination will bring Fadim to the front", nil)];
	} else {
		[shortcutRecorder setEnabled:NO];
		
		[label_shortcutRecorder setLocalizedString:AILocalizedString(@"You are using an old-style (rsrc) keyboard layout which Fadim does not support.", nil)];
	}
	
	CFRelease(currentLayout);

    [self configureControlDimming];
}

- (void)dealloc
{
    self.shortcutRecorder = nil;

    [super dealloc];
}

//Called in response to all preference controls, applies new settings
- (IBAction)changePreference:(id)sender
{
    if (sender == popUp_tabKeys) {
		AITabKeys keySelect = (AITabKeys)[[sender selectedItem] tag];

		[adium.preferenceController setPreference:[NSNumber numberWithInt:keySelect]
											 forKey:KEY_TAB_SWITCH_KEYS
											  group:PREF_GROUP_CHAT_CYCLING];
		
	} else if (sender == popUp_sendKeys) {
		AISendKeys 	keySelect = (AISendKeys)[[sender selectedItem] tag];
		BOOL		sendOnEnter = (keySelect == AISendOnEnter || keySelect == AISendOnBoth);
		BOOL		sendOnReturn = (keySelect == AISendOnReturn || keySelect == AISendOnBoth);
		
		[adium.preferenceController setPreference:[NSNumber numberWithInt:sendOnEnter]
											 forKey:SEND_ON_ENTER
											  group:PREF_GROUP_GENERAL];
		[adium.preferenceController setPreference:[NSNumber numberWithInt:sendOnReturn]
											 forKey:SEND_ON_RETURN
                                              group:PREF_GROUP_GENERAL];
	}
}

/*!
 * @brief Hide the nib's update checkboxes and close the gap they leave
 *
 * Fadim has no updater. The checkboxes and their "Updates:" label stay in the view, hidden, because
 * the nib's outlets do not retain them.
 */
- (void)removeUpdateControls
{
	NSView *pane = [checkBox_updatesAutomatic superview];
	NSArray *updateControls = [NSArray arrayWithObjects:checkBox_updatesAutomatic, checkBox_updatesProfileInfo, checkBox_updatesIncludeBetas, nil];
	CGFloat top = NSMaxY([checkBox_updatesAutomatic frame]), bottom = top;
	for (NSView *control in updateControls) bottom = MIN(bottom, NSMinY([control frame]));

	NSMutableArray *hidden = [NSMutableArray arrayWithArray:updateControls];
	for (NSView *subview in [pane subviews]) {
		// The "Updates:" label sits left of the first checkbox, on the same line.
		if ([subview isKindOfClass:[NSTextField class]] &&
			fabs(NSMidY([subview frame]) - NSMidY([checkBox_updatesAutomatic frame])) < 4 &&
			NSMaxX([subview frame]) <= NSMinX([checkBox_updatesAutomatic frame]) + 4) {
			[hidden addObject:subview];
		}
	}
	for (NSView *subview in hidden) [subview setHidden:YES];

	CGFloat lowestAbove = CGFLOAT_MAX;
	for (NSView *subview in [pane subviews]) {
		if (![subview isHidden] && NSMinY([subview frame]) >= top) lowestAbove = MIN(lowestAbove, NSMinY([subview frame]));
	}
	if (lowestAbove == CGFLOAT_MAX) return;

	CGFloat shift = lowestAbove - bottom;
	for (NSView *subview in [pane subviews]) {
		if (NSMinY([subview frame]) >= top) [subview setFrameOrigin:NSMakePoint(NSMinX([subview frame]), NSMinY([subview frame]) - shift)];
	}
	NSSize size = [pane frame].size;
	size.height -= shift;
	[pane setFrameSize:size];
}

/*!
 * @brief Put the log retention menu where the nib has Adium's "Log OTR-secured chats" checkbox
 */
- (void)replaceSecureChatLoggingWithLogRetention
{
	NSButton *secureChats = nil;
	for (NSView *subview in [[checkBox_messagesInTabs superview] subviews]) {
		NSString *keyPath = [[subview infoForBinding:NSValueBinding] objectForKey:NSObservedKeyPathKey];
		if ([subview isKindOfClass:[NSButton class]] && [keyPath hasSuffix:KEY_LOGGER_SECURE_CHATS]) secureChats = (NSButton *)subview;
	}
	if (!secureChats) return;
	[secureChats setHidden:YES];

	NSRect row = [secureChats frame];
	NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
	[label setStringValue:AILocalizedString(@"Keep logs:", "Label before the menu that chooses how long chat logs are kept")];
	[label setEditable:NO];
	[label setBordered:NO];
	[label setDrawsBackground:NO];
	[label setFont:[secureChats font]];
	[label sizeToFit];
	[label setFrameOrigin:NSMakePoint(NSMinX(row) + 1, NSMidY(row) - NSHeight([label frame]) / 2)];

	NSPopUpButton *menu = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(NSMaxX([label frame]) + 6, NSMidY(row) - 13, 150, 26) pullsDown:NO] autorelease];
	[menu setFont:[secureChats font]];
	NSArray *choices = [NSArray arrayWithObjects:
						[NSArray arrayWithObjects:AILocalizedString(@"Forever", "Keep logs: forever"), [NSNumber numberWithInt:0], nil],
						[NSArray arrayWithObjects:AILocalizedString(@"For a year", "Keep logs: for a year"), [NSNumber numberWithInt:365], nil],
						[NSArray arrayWithObjects:AILocalizedString(@"For six months", "Keep logs: for six months"), [NSNumber numberWithInt:183], nil],
						[NSArray arrayWithObjects:AILocalizedString(@"For three months", "Keep logs: for three months"), [NSNumber numberWithInt:92], nil],
						[NSArray arrayWithObjects:AILocalizedString(@"For a month", "Keep logs: for a month"), [NSNumber numberWithInt:31], nil],
						[NSArray arrayWithObjects:AILocalizedString(@"For a week", "Keep logs: for a week"), [NSNumber numberWithInt:7], nil],
						nil];
	for (NSArray *choice in choices) {
		[menu addItemWithTitle:[choice objectAtIndex:0]];
		[[menu lastItem] setTag:[[choice objectAtIndex:1] integerValue]];
	}
	NSInteger days = [[adium.preferenceController preferenceForKey:KEY_LOGGER_KEEP_DAYS group:PREF_GROUP_LOGGING] integerValue];
	if (![menu selectItemWithTag:days]) [menu selectItemWithTag:0];
	[menu setTarget:self];
	[menu setAction:@selector(changeLogRetention:)];
	[menu setToolTip:AILocalizedString(@"Older logs are deleted from your Mac. They cannot be recovered.", nil)];

	NSDictionary *enabled = [secureChats infoForBinding:NSEnabledBinding];
	if (enabled) {
		[menu bind:NSEnabledBinding toObject:[enabled objectForKey:NSObservedObjectKey]
	   withKeyPath:[enabled objectForKey:NSObservedKeyPathKey] options:[enabled objectForKey:NSOptionsKey]];
	}

	[[secureChats superview] addSubview:label];
	[[secureChats superview] addSubview:menu];
}

- (IBAction)changeLogRetention:(id)sender
{
	NSInteger days = [[sender selectedItem] tag];
	[adium.preferenceController setPreference:(days > 0 ? [NSNumber numberWithInteger:days] : nil)
									   forKey:KEY_LOGGER_KEEP_DAYS
										group:PREF_GROUP_LOGGING];
}

//Dim controls as needed
- (void)configureControlDimming
{
	[checkBox_arrangeByGroup setEnabled:[checkBox_messagesInTabs state]];
}

/*!
 * @brief Construct our menu by hand for easy localization
 */
- (NSMenu *)tabChangeKeysMenu
{
	NSMenu		*menu = [[NSMenu allocWithZone:[NSMenu menuZone]] init];
#define PLACE_OF_INTEREST_SIGN	"\u2318"
#define LEFTWARDS_ARROW			"\u2190"
#define RIGHTWARDS_ARROW		"\u2192"
#define SHIFT_ARROW				"\u21E7"
#define OPTION_KEY				"\u2325"
#define TAB_KEY					"\u21E5"
	
	[menu addItemWithTitle:[NSString stringWithFormat:AILocalizedString(@"Ctrl + Tab (%@ and %@)","Ctrl/Ctrl+Shift + Tab key word"),
							[NSString stringWithUTF8String:"^" TAB_KEY],
							[NSString stringWithUTF8String:"^" SHIFT_ARROW TAB_KEY]]
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AICtrlTab];
	
	[menu addItemWithTitle:[NSString stringWithFormat:AILocalizedString(@"Arrows (%@ and %@)","Directional arrow keys word"),
							[NSString stringWithUTF8String:PLACE_OF_INTEREST_SIGN LEFTWARDS_ARROW],
							[NSString stringWithUTF8String:PLACE_OF_INTEREST_SIGN RIGHTWARDS_ARROW]]
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AISwitchArrows];
	
	[menu addItemWithTitle:[NSString stringWithFormat:AILocalizedString(@"Shift + Arrows (%@ and %@)","Shift key word + Directional arrow keys word"),
							[NSString stringWithUTF8String:SHIFT_ARROW PLACE_OF_INTEREST_SIGN LEFTWARDS_ARROW],
							[NSString stringWithUTF8String:SHIFT_ARROW PLACE_OF_INTEREST_SIGN RIGHTWARDS_ARROW]]
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AISwitchShiftArrows];
	
	[menu addItemWithTitle:[NSString stringWithFormat:AILocalizedString(@"Option + Arrows (%@ and %@)","Option key word + Directional arrow keys word"),
							[NSString stringWithUTF8String:OPTION_KEY PLACE_OF_INTEREST_SIGN LEFTWARDS_ARROW],
							[NSString stringWithUTF8String:OPTION_KEY PLACE_OF_INTEREST_SIGN RIGHTWARDS_ARROW]]
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AIOptArrows];	
	
	[menu addItemWithTitle:[NSString stringWithFormat:AILocalizedString(@"Brackets (%@ and %@)","Word for [ and ] keys"),
							[NSString stringWithUTF8String:PLACE_OF_INTEREST_SIGN "["],
							[NSString stringWithUTF8String:PLACE_OF_INTEREST_SIGN "]"]]
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AIBrackets];
	
	[menu addItemWithTitle:[NSString stringWithFormat:AILocalizedString(@"Curly braces (%@ and %@)","Word for { and } keys"),
							[NSString stringWithUTF8String:PLACE_OF_INTEREST_SIGN "{"],
							[NSString stringWithUTF8String:PLACE_OF_INTEREST_SIGN "}"]]
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AIBraces];
	
	return [menu autorelease];		
}

- (void)hotKeyRecorderField:(AIHotKeyRecorderField *)field didChangeKeyCombo:(SGKeyCombo *)keyCombo
{
	if (field == shortcutRecorder) {
		[adium.preferenceController setPreference:[keyCombo plistRepresentation]
										   forKey:KEY_GENERAL_HOTKEY
											group:PREF_GROUP_GENERAL];
	}
}

/*!
 * @brief Construct our menu by hand for easy localization
 */
- (NSMenu *)sendKeysMenu
{
	NSMenu		*menu = [[NSMenu allocWithZone:[NSMenu menuZone]] init];

	[menu addItemWithTitle:AILocalizedString(@"Enter","Enter key for sending messages")
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AISendOnEnter];

	[menu addItemWithTitle:AILocalizedString(@"Return","Return key for sending messages")
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AISendOnReturn];

	[menu addItemWithTitle:AILocalizedString(@"Enter and Return","Enter and return key for sending messages")
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AISendOnBoth];

	return [menu autorelease];		
}

- (IBAction)configureLogCertainAccounts:(id)sender
{
	AILogByAccountWindowController *windowController = [[AILogByAccountWindowController alloc] initWithWindowNibName:@"AILogByAccountWindow"];
	
	[NSApp beginSheet:windowController.window
	   modalForWindow:self.view.window
		modalDelegate:self
	   didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:)
		  contextInfo:nil];
}

- (void)sheetDidEnd:(NSWindow *)sheet returnCode:(NSInteger)returnCode contextInfo:(void *)contextInfo
{
	[sheet orderOut:nil];
	[sheet.windowController release];
}
								
- (NSMenu *)tabPositionMenu
{
	NSMenu		*menu = [[NSMenu allocWithZone:[NSMenu menuZone]] init];
	
	[menu addItemWithTitle:AILocalizedString(@"Top","Position menu item for tabs at the top of the message window")
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AdiumTabPositionTop];
	
	[menu addItemWithTitle:AILocalizedString(@"Bottom","Position menu item for tabs at the bottom of the message window")
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AdiumTabPositionBottom];
	
	[menu addItemWithTitle:AILocalizedString(@"Left","Position menu item for tabs at the left of the message window")
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AdiumTabPositionLeft];

	[menu addItemWithTitle:AILocalizedString(@"Right","Position menu item for tabs at the right of the message window")
					target:nil
					action:nil
			 keyEquivalent:@""
					   tag:AdiumTabPositionRight];
	
	return [menu autorelease];
}

- (BOOL)chatHistoryDisplayActive
{
	return ([[adium.preferenceController preferenceForKey:@"Display Message Context" group:@"Message Context Display"] boolValue] &&
			[[adium.preferenceController preferenceForKey:@"Enable Logging" group:@"Logging"] boolValue]);
}
- (void)setChatHistoryDisplayActive:(BOOL)flag
{
	[adium.preferenceController setPreference:[NSNumber	numberWithBool:flag]
	 forKey:@"Display Message Context"
	 group:@"Message Context Display"];
}

@end
