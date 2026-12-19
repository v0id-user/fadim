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

#import "ESIRCAccountViewController.h"
#import "ESIRCAccount.h"
#import "FDIRCSession.h"
#import "FDIRCCertificateTrust.h"
#import "FDIRCClientCertificate.h"
#import <Adium/AIAccount.h>
#import <AIUtilities/AIPopUpButtonAdditions.h>

static const CGFloat FDRowHeight = 30.0;

@implementation ESIRCAccountViewController {
	NSPopUpButton *_popUpAuthentication;
	NSTextField *_textFieldSASLUsername;
	NSPopUpButton *_popUpClientCertificate;
	NSTextField *_textFieldQuitMessage;
	NSButton *_checkboxCTCPVersion;
	NSButton *_checkboxCTCPTime;
	NSTextField *_labelTrusted;
	NSButton *_buttonForgetTrusted;
}

- (NSString *)nibName
{
	return @"ESIRCAccountView";
}

- (void)awakeFromNib
{
	[super awakeFromNib];
	popUp_encoding.menu = [self encodingMenu];
	checkbox_useSSL.title = AILocalizedString(@"Encrypt connection using TLS", nil);
	textField_connectPort.placeholderString = @"6697";
	[self addAuthenticationRows];
	[self addQuitMessageRow];
	[self buildPrivacyView];
}

#pragma mark Building

- (NSTextField *)labelWithString:(NSString *)string frame:(NSRect)frame
{
	NSTextField *label = [NSTextField labelWithString:string];
	label.alignment = NSTextAlignmentRight;
	label.frame = frame;
	label.autoresizingMask = NSViewMinYMargin;
	return label;
}

/// Grow a view without moving its controls: the nib pins them to the top, so autoresizing would carry them
/// up into the rows being made.
- (void)growView:(NSView *)view by:(CGFloat)height
{
	BOOL autoresizes = view.autoresizesSubviews;
	view.autoresizesSubviews = NO;
	NSRect frame = view.frame;
	frame.size.height += height;
	view.frame = frame;
	view.autoresizesSubviews = autoresizes;
}

/// Make room for a row at the bottom of a view, moving what is there up.
- (CGFloat)openRowAtBottomOfView:(NSView *)view height:(CGFloat)height
{
	for (NSView *subview in view.subviews) {
		NSRect frame = subview.frame;
		frame.origin.y += height;
		subview.frame = frame;
	}
	[self growView:view by:height];
	return 0;
}

/// Make room for rows at the top of a view.
- (CGFloat)openRowsAtTopOfView:(NSView *)view height:(CGFloat)height
{
	CGFloat top = view.frame.size.height;
	[self growView:view by:height];
	return top;
}

- (void)addAuthenticationRows
{
	CGFloat base = [self openRowsAtTopOfView:view_options height:FDRowHeight * 3];

	_popUpClientCertificate = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(139, base + 2, 240, 26) pullsDown:NO];
	_popUpClientCertificate.target = self;
	_popUpClientCertificate.action = @selector(changedPreference:);
	_popUpClientCertificate.autoresizingMask = NSViewMinYMargin;
	_popUpClientCertificate.toolTip = AILocalizedString(@"A certificate from your keychain to present to the server, for SASL EXTERNAL or for services that recognize its fingerprint. macOS asks before Fadim uses its private key.", nil);
	[view_options addSubview:[self labelWithString:AILocalizedString(@"Client certificate:", nil) frame:NSMakeRect(-2, base + 7, 140, 17)]];
	[view_options addSubview:_popUpClientCertificate];
	base += FDRowHeight;

	_popUpAuthentication = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(139, base + FDRowHeight + 2, 240, 26) pullsDown:NO];
	NSArray *modes = @[@[AILocalizedString(@"Automatic", "IRC authentication: SASL when offered, else server password"), @(FDIRCAuthenticationAutomatic)],
	                   @[AILocalizedString(@"SASL (account and password)", nil), @(FDIRCAuthenticationSASLPlain)],
	                   @[AILocalizedString(@"SASL EXTERNAL (client certificate)", nil), @(FDIRCAuthenticationSASLExternal)],
	                   @[AILocalizedString(@"Server password (PASS)", nil), @(FDIRCAuthenticationServerPassword)],
	                   @[AILocalizedString(@"None", "IRC authentication: send no password"), @(FDIRCAuthenticationNone)]];
	for (NSArray *mode in modes) {
		[_popUpAuthentication addItemWithTitle:mode[0]];
		_popUpAuthentication.lastItem.representedObject = mode[1];
	}
	_popUpAuthentication.target = self;
	_popUpAuthentication.action = @selector(changedPreference:);
	_popUpAuthentication.toolTip = AILocalizedString(@"Automatic signs in with SASL when the server offers it, and otherwise sends the password as the server password. A server that requires SASL never gets the password any other way.", nil);
	[view_options addSubview:[self labelWithString:AILocalizedString(@"Authentication:", nil) frame:NSMakeRect(-2, base + FDRowHeight + 7, 140, 17)]];
	[view_options addSubview:_popUpAuthentication];

	_textFieldSASLUsername = [[NSTextField alloc] initWithFrame:NSMakeRect(142, base + 4, 236, 22)];
	_textFieldSASLUsername.placeholderString = AILocalizedString(@"Same as nickname", nil);
	_textFieldSASLUsername.autoresizingMask = NSViewMinYMargin;
	[view_options addSubview:[self labelWithString:AILocalizedString(@"Account name:", "SASL account name") frame:NSMakeRect(-2, base + 7, 140, 17)]];
	[view_options addSubview:_textFieldSASLUsername];
	_popUpAuthentication.autoresizingMask = NSViewMinYMargin;
}

- (void)addQuitMessageRow
{
	if (!view_profile) return;
	[self openRowAtBottomOfView:view_profile height:FDRowHeight];
	_textFieldQuitMessage = [[NSTextField alloc] initWithFrame:NSMakeRect(135, 0, 205, 22)];
	_textFieldQuitMessage.placeholderString = @"Fadim";
	[view_profile addSubview:[self labelWithString:AILocalizedString(@"Quit message:", nil) frame:NSMakeRect(4, 3, 126, 17)]];
	[view_profile addSubview:_textFieldQuitMessage];
}

- (NSButton *)checkboxWithTitle:(NSString *)title frame:(NSRect)frame
{
	NSButton *checkbox = [NSButton checkboxWithTitle:title target:self action:@selector(changedPreference:)];
	checkbox.frame = frame;
	return checkbox;
}

- (NSTextField *)noteWithString:(NSString *)string frame:(NSRect)frame
{
	NSTextField *note = [NSTextField wrappingLabelWithString:string];
	note.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
	note.textColor = [NSColor secondaryLabelColor];
	note.frame = frame;
	return note;
}

- (void)buildPrivacyView
{
	view_privacy = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 440, 216)];

	[view_privacy addSubview:[self noteWithString:AILocalizedString(@"CTCP requests let anyone on the network ask your client about you. Fadim always answers PING and CLIENTINFO; the replies below are off unless you turn them on.", nil)
	                                        frame:NSMakeRect(17, 170, 406, 42)]];
	_checkboxCTCPVersion = [self checkboxWithTitle:AILocalizedString(@"Answer VERSION requests (reveals that you use Fadim)", nil) frame:NSMakeRect(17, 142, 406, 18)];
	_checkboxCTCPTime = [self checkboxWithTitle:AILocalizedString(@"Answer TIME requests (reveals your local time and time zone)", nil) frame:NSMakeRect(17, 118, 406, 18)];
	[view_privacy addSubview:_checkboxCTCPVersion];
	[view_privacy addSubview:_checkboxCTCPTime];

	[view_privacy addSubview:[self noteWithString:AILocalizedString(@"Fadim refuses file transfers and direct connections (DCC); they would reveal your IP address.", nil)
	                                        frame:NSMakeRect(17, 80, 406, 30)]];

	_labelTrusted = [self noteWithString:@"" frame:NSMakeRect(17, 36, 300, 36)];
	[view_privacy addSubview:_labelTrusted];
	_buttonForgetTrusted = [NSButton buttonWithTitle:AILocalizedString(@"Forget", "Forget trusted certificates") target:self action:@selector(forgetTrustedCertificates:)];
	_buttonForgetTrusted.frame = NSMakeRect(323, 38, 100, 28);
	[view_privacy addSubview:_buttonForgetTrusted];
}

- (NSMenu *)encodingMenu
{
	NSMenu *menu = [[NSMenu alloc] init];
	menu.autoenablesItems = NO;
	NSArray *groups = @[@[@"Unicode", @[@"UTF-8"]],
	                    @[AILocalizedString(@"Western European", nil), @[@"ISO-8859-1", @"ISO-8859-15", @"windows-1252", @"macintosh"]],
	                    @[AILocalizedString(@"Central and Eastern European", nil), @[@"ISO-8859-2", @"windows-1250", @"ISO-8859-5", @"windows-1251", @"KOI8-R", @"KOI8-U"]],
	                    @[AILocalizedString(@"Arabic, Hebrew, Greek, Turkish", nil), @[@"ISO-8859-6", @"windows-1256", @"ISO-8859-8", @"windows-1255", @"ISO-8859-7", @"windows-1253", @"ISO-8859-9", @"windows-1254"]],
	                    @[AILocalizedString(@"East Asian", nil), @[@"Shift_JIS", @"ISO-2022-JP", @"EUC-JP", @"GB18030", @"Big5", @"EUC-KR"]]];
	for (NSArray *group in groups) {
		if (menu.numberOfItems) [menu addItem:[NSMenuItem separatorItem]];
		NSMenuItem *heading = [menu addItemWithTitle:group[0] action:nil keyEquivalent:@""];
		heading.enabled = NO;
		for (NSString *name in group[1]) {
			CFStringEncoding encoding = CFStringConvertIANACharSetNameToEncoding((__bridge CFStringRef)name);
			if (encoding == kCFStringEncodingInvalidId) continue;
			NSString *title = [NSString localizedNameOfStringEncoding:CFStringConvertEncodingToNSStringEncoding(encoding)];
			NSMenuItem *item = [menu addItemWithTitle:title.length ? title : name action:nil keyEquivalent:@""];
			item.representedObject = name;
			item.indentationLevel = 1;
		}
	}
	return menu;
}

#pragma mark Configuration

- (void)configureForAccount:(AIAccount *)inAccount
{
	[super configureForAccount:inAccount];
	ESIRCAccount *ircAccount = (ESIRCAccount *)account;

	NSString *encoding = [account preferenceForKey:KEY_IRC_ENCODING group:GROUP_ACCOUNT_STATUS] ?: @"UTF-8";
	if (![popUp_encoding selectItemWithRepresentedObject:encoding]) [popUp_encoding selectItemWithRepresentedObject:@"UTF-8"];

	checkbox_useSSL.state = [[account preferenceForKey:KEY_IRC_USE_SSL group:GROUP_ACCOUNT_STATUS] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
	textField_connectHost.enabled = !account.online;

	NSString *commands = [account preferenceForKey:KEY_IRC_COMMANDS group:GROUP_ACCOUNT_STATUS] ?: @"";
	[textView_commands.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:commands]];

	textField_username.stringValue = [account preferenceForKey:KEY_IRC_USERNAME group:GROUP_ACCOUNT_STATUS] ?: @"";
	textField_username.placeholderString = ircAccount.defaultUsername;
	textField_realname.stringValue = [account preferenceForKey:KEY_IRC_REALNAME group:GROUP_ACCOUNT_STATUS] ?: @"";
	textField_realname.placeholderString = ircAccount.defaultRealname;
	_textFieldQuitMessage.stringValue = [account preferenceForKey:KEY_IRC_QUIT_MESSAGE group:GROUP_ACCOUNT_STATUS] ?: @"";

	NSNumber *mode = [account preferenceForKey:KEY_IRC_AUTHENTICATION group:GROUP_ACCOUNT_STATUS] ?: @(FDIRCAuthenticationAutomatic);
	if (![_popUpAuthentication selectItemWithRepresentedObject:mode]) [_popUpAuthentication selectItemAtIndex:0];
	_textFieldSASLUsername.stringValue = [account preferenceForKey:KEY_IRC_SASL_USERNAME group:GROUP_ACCOUNT_STATUS] ?: @"";
	[self updateClientCertificates];

	_checkboxCTCPVersion.state = [[account preferenceForKey:KEY_IRC_CTCP_VERSION group:GROUP_ACCOUNT_STATUS] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
	_checkboxCTCPTime.state = [[account preferenceForKey:KEY_IRC_CTCP_TIME group:GROUP_ACCOUNT_STATUS] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;

	[self updateTrustedCertificates];
	[self updateAuthenticationControls];
}

- (void)updateTrustedCertificates
{
	NSArray *trusted = [account preferenceForKey:KEY_IRC_TRUSTED_CERTIFICATES group:GROUP_ACCOUNT_STATUS];
	if (trusted.count) {
		_labelTrusted.stringValue = [NSString stringWithFormat:AILocalizedString(@"You trusted %lu certificate(s) for this account that macOS could not verify.", nil), (unsigned long)trusted.count];
		_labelTrusted.toolTip = [[trusted valueForKey:@"description"] componentsJoinedByString:@"\n"];
	} else {
		_labelTrusted.stringValue = AILocalizedString(@"Server certificates are checked by macOS. You have not trusted any other certificate for this account.", nil);
		_labelTrusted.toolTip = nil;
	}
	_buttonForgetTrusted.enabled = trusted.count > 0;
}

- (void)forgetTrustedCertificates:(id)sender
{
	[account setPreference:nil forKey:KEY_IRC_TRUSTED_CERTIFICATES group:GROUP_ACCOUNT_STATUS];
	[self updateTrustedCertificates];
}

/// List the keychain's certificates, with the account's choice selected. A chosen certificate that is no
/// longer in the keychain stays listed, marked missing, so saving does not quietly drop it.
- (void)updateClientCertificates
{
	NSString *chosen = [account preferenceForKey:KEY_IRC_CLIENT_CERTIFICATE group:GROUP_ACCOUNT_STATUS];
	NSMenu *menu = [[NSMenu alloc] init];
	[menu addItemWithTitle:AILocalizedString(@"None", "No client certificate") action:nil keyEquivalent:@""];
	BOOL found = NO;
	for (FDIRCClientCertificate *certificate in [FDIRCClientCertificate availableCertificates]) {
		if (menu.numberOfItems == 1) [menu addItem:[NSMenuItem separatorItem]];
		NSMenuItem *item = [menu addItemWithTitle:certificate.name action:nil keyEquivalent:@""];
		item.representedObject = certificate.fingerprint;
		item.toolTip = [FDIRCCertificateTrust displayFingerprint:certificate.fingerprint];
		found = found || [certificate.fingerprint isEqualToString:chosen];
	}
	if (chosen.length && !found) {
		[menu addItem:[NSMenuItem separatorItem]];
		NSMenuItem *item = [menu addItemWithTitle:AILocalizedString(@"Missing certificate", "A chosen client certificate that is no longer in the keychain") action:nil keyEquivalent:@""];
		item.representedObject = chosen;
		item.toolTip = [FDIRCCertificateTrust displayFingerprint:chosen];
	}
	_popUpClientCertificate.menu = menu;
	if (!chosen.length || ![_popUpClientCertificate selectItemWithRepresentedObject:chosen]) [_popUpClientCertificate selectItemAtIndex:0];
}

- (void)updateAuthenticationControls
{
	FDIRCAuthenticationMode mode = (FDIRCAuthenticationMode)[_popUpAuthentication.selectedItem.representedObject integerValue];
	_textFieldSASLUsername.enabled = (mode == FDIRCAuthenticationAutomatic || mode == FDIRCAuthenticationSASLPlain);
	textField_password.enabled = (mode != FDIRCAuthenticationNone && mode != FDIRCAuthenticationSASLExternal);
}

- (IBAction)changedPreference:(id)sender
{
	if (sender == checkbox_useSSL) {
		// Follow the usual port for the choice, unless the user typed another one.
		NSString *port = textField_connectPort.stringValue;
		if (checkbox_useSSL.state == NSControlStateValueOn && [port isEqualToString:@"6667"]) textField_connectPort.stringValue = @"6697";
		if (checkbox_useSSL.state == NSControlStateValueOff && [port isEqualToString:@"6697"]) textField_connectPort.stringValue = @"6667";
	}
	[self updateAuthenticationControls];
	[super changedPreference:sender];
}

- (void)saveConfiguration
{
	[super saveConfiguration];

	[account setPreference:popUp_encoding.selectedItem.representedObject forKey:KEY_IRC_ENCODING group:GROUP_ACCOUNT_STATUS];
	[account setPreference:@(checkbox_useSSL.state == NSControlStateValueOn) forKey:KEY_IRC_USE_SSL group:GROUP_ACCOUNT_STATUS];
	[account setPreference:textView_commands.textStorage.string forKey:KEY_IRC_COMMANDS group:GROUP_ACCOUNT_STATUS];
	[account setPreference:(textField_username.stringValue.length ? textField_username.stringValue : nil) forKey:KEY_IRC_USERNAME group:GROUP_ACCOUNT_STATUS];
	[account setPreference:(textField_realname.stringValue.length ? textField_realname.stringValue : nil) forKey:KEY_IRC_REALNAME group:GROUP_ACCOUNT_STATUS];
	[account setPreference:(_textFieldQuitMessage.stringValue.length ? _textFieldQuitMessage.stringValue : nil) forKey:KEY_IRC_QUIT_MESSAGE group:GROUP_ACCOUNT_STATUS];
	[account setPreference:_popUpAuthentication.selectedItem.representedObject forKey:KEY_IRC_AUTHENTICATION group:GROUP_ACCOUNT_STATUS];
	[account setPreference:(_textFieldSASLUsername.stringValue.length ? _textFieldSASLUsername.stringValue : nil) forKey:KEY_IRC_SASL_USERNAME group:GROUP_ACCOUNT_STATUS];
	[account setPreference:_popUpClientCertificate.selectedItem.representedObject forKey:KEY_IRC_CLIENT_CERTIFICATE group:GROUP_ACCOUNT_STATUS];
	[account setPreference:@(_checkboxCTCPVersion.state == NSControlStateValueOn) forKey:KEY_IRC_CTCP_VERSION group:GROUP_ACCOUNT_STATUS];
	[account setPreference:@(_checkboxCTCPTime.state == NSControlStateValueOn) forKey:KEY_IRC_CTCP_TIME group:GROUP_ACCOUNT_STATUS];
}

@end
