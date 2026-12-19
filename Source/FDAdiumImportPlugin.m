/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

// File > Import from Adium…: copies IRC accounts and transcripts from an Adium profile, when the user
// asks and after saying what will be copied. Adium's files are only read.

#import <Adium/AIPlugin.h>
#import <Adium/AIAccount.h>
#import <Adium/AIService.h>
#import <Adium/AIAccountControllerProtocol.h>
#import <Adium/AIMenuControllerProtocol.h>
#import <AIUtilities/AIStringAdditions.h>
#import <AIUtilities/AIStringUtilities.h>
#import "AILoggerPlugin.h"
#import "FDAdiumImport.h"

@interface FDAdiumImportPlugin : AIPlugin
@end

@implementation FDAdiumImportPlugin {
	NSMenuItem *_menuItem;
	/// While transcripts are being copied, the menu item waits.
	BOOL _copying;
}

- (void)installPlugin
{
	_menuItem = [[NSMenuItem alloc] initWithTitle:[AILocalizedString(@"Import from Adium", nil) stringByAppendingEllipsis]
	                                       action:@selector(importFromAdium:)
	                                keyEquivalent:@""];
	_menuItem.target = self;
	[adium.menuController addMenuItem:_menuItem toLocation:LOC_File_Additions];
}

- (void)uninstallPlugin
{
	[adium.menuController removeMenuItem:_menuItem];
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem
{
	return !_copying;
}

/// Whether Fadim already has an IRC account with this name on this server.
- (BOOL)hasAccountLike:(FDAdiumImportAccount *)imported
{
	for (AIAccount *account in adium.accountController.accounts) {
		if (![account.service.serviceID isEqualToString:@"IRC"]) continue;
		if ([account.UID caseInsensitiveCompare:imported.UID] != NSOrderedSame) continue;
		NSString *host = [account preferenceForKey:KEY_CONNECT_HOST group:GROUP_ACCOUNT_STATUS];
		if ((!host && !imported.host) || (host && imported.host && [host caseInsensitiveCompare:imported.host] == NSOrderedSame)) return YES;
	}
	return NO;
}

static NSButton *FDCheckbox(NSString *title, BOOL enabled)
{
	NSButton *box = [NSButton checkboxWithTitle:title target:nil action:NULL];
	box.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
	box.enabled = enabled;
	return box;
}

- (IBAction)importFromAdium:(id)sender
{
	FDAdiumImport *import = [[FDAdiumImport alloc] initWithProfile:[FDAdiumImport defaultProfilePath]];
	if (!import) {
		NSAlert *none = [[NSAlert alloc] init];
		none.messageText = AILocalizedString(@"Fadim found no Adium settings to import.", nil);
		none.informativeText = AILocalizedString(@"Adium keeps them in your home folder, under Library/Application Support/Adium 2.0.", nil);
		[none runModal];
		return;
	}

	NSMutableArray<FDAdiumImportAccount *> *newAccounts = [NSMutableArray array];
	NSUInteger commandsLeftOut = 0;
	for (FDAdiumImportAccount *account in import.accounts) {
		if ([self hasAccountLike:account]) continue;
		[newAccounts addObject:account];
		commandsLeftOut += account.commandsLeftOut;
	}
	NSUInteger transcripts = import.transcripts.count;

	NSButton *accountsBox = FDCheckbox(newAccounts.count
		? [NSString stringWithFormat:AILocalizedString(@"IRC accounts (%lu)", nil), (unsigned long)newAccounts.count]
		: AILocalizedString(@"IRC accounts (none that Fadim does not have)", nil), newAccounts.count > 0);
	NSButton *transcriptsBox = FDCheckbox([NSString stringWithFormat:AILocalizedString(@"Chat transcripts (%lu)", nil), (unsigned long)transcripts], transcripts > 0);
	NSStackView *choices = [NSStackView stackViewWithViews:@[accountsBox, transcriptsBox]];
	choices.orientation = NSUserInterfaceLayoutOrientationVertical;
	choices.alignment = NSLayoutAttributeLeading;
	choices.spacing = 6;
	choices.frame = NSMakeRect(0, 0, 320, 44);

	NSMutableString *about = [NSMutableString stringWithString:AILocalizedString(@"Fadim copies what you choose and leaves Adium's files as they are. Passwords are not imported: Fadim asks for each one when its account connects. Imported accounts start disabled; turn them on in Accounts.", nil)];
	if (commandsLeftOut) {
		[about appendString:@"\n\n"];
		[about appendString:AILocalizedString(@"Connect commands that send a password are left out.", nil)];
	}
	NSAlert *ask = [[NSAlert alloc] init];
	ask.messageText = AILocalizedString(@"Import from Adium?", nil);
	ask.informativeText = about;
	ask.accessoryView = choices;
	[ask addButtonWithTitle:AILocalizedString(@"Import", nil)];
	[ask addButtonWithTitle:AILocalizedString(@"Cancel", nil)];
	if ([ask runModal] != NSAlertFirstButtonReturn) return;

	NSUInteger accountsAdded = 0;
	if (accountsBox.state == NSControlStateValueOn) {
		AIService *service = [adium.accountController firstServiceWithServiceID:@"IRC"];
		for (FDAdiumImportAccount *imported in newAccounts) {
			AIAccount *account = [adium.accountController createAccountWithService:service UID:imported.UID];
			if (!account) continue;
			[imported.preferences enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
				[account setPreference:value forKey:key group:GROUP_ACCOUNT_STATUS];
			}];
			[adium.accountController addAccount:account];
			accountsAdded++;
		}
	}

	if (transcriptsBox.state != NSControlStateValueOn) {
		[self reportAccounts:accountsAdded transcripts:0 skipped:0 error:nil];
		return;
	}
	// Years of transcripts take a while to copy; Fadim stays usable meanwhile.
	_copying = YES;
	NSString *logs = [AILoggerPlugin logBasePath];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSUInteger copied = 0, skipped = 0;
		NSError *error = nil;
		BOOL copiedAll = [import copyTranscriptsTo:logs copied:&copied skipped:&skipped error:&error];
		dispatch_async(dispatch_get_main_queue(), ^{
			self->_copying = NO;
			[[NSNotificationCenter defaultCenter] postNotificationName:FDTranscriptsAddedNotification object:import.transcripts];
			[self reportAccounts:accountsAdded transcripts:copied skipped:skipped error:copiedAll ? nil : (error ?: [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:nil])];
		});
	});
}

- (void)reportAccounts:(NSUInteger)accountsAdded transcripts:(NSUInteger)copied skipped:(NSUInteger)skipped error:(NSError *)error
{
	NSAlert *done = [[NSAlert alloc] init];
	done.messageText = AILocalizedString(@"The import from Adium is done.", nil);
	NSMutableArray *notes = [NSMutableArray arrayWithObject:[NSString stringWithFormat:
		AILocalizedString(@"IRC accounts added: %lu\nChat transcripts copied: %lu", nil), (unsigned long)accountsAdded, (unsigned long)copied]];
	if (skipped) [notes addObject:[NSString stringWithFormat:AILocalizedString(@"%lu transcripts were already in Fadim and were left as they are.", nil), (unsigned long)skipped]];
	if (error) [notes addObject:[NSString stringWithFormat:AILocalizedString(@"Some transcripts could not be copied: %@", nil), error.localizedDescription]];
	done.informativeText = [notes componentsJoinedByString:@"\n\n"];
	[done runModal];
}

@end
