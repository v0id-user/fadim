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

#import "AIURLHandlerPlugin.h"
#import "AIURLHandlerAdvancedPreferences.h"
#import "AITemporaryIRCAccountWindowController.h"
#import "ESIRCAccount.h"
#import "FDIRCLink.h"

#import <Adium/AIAccountControllerProtocol.h>
#import <Adium/AIPreferenceControllerProtocol.h>
#import <Adium/AIService.h>
#import <Adium/AIAccount.h>

@interface AIURLHandlerPlugin()
- (void)checkHandledSchemes;
- (void)handleURL:(NSNotification *)notification;
@end

/*!
 * @class AIURLHandlerPlugin
 *
 * Opens irc:// and ircs:// links: the channel or private chat they name, on the IRC account for that
 * server, or through a temporary account when none matches.
 *
 * It also manages whether Fadim is the default application for those schemes. Fadim takes a scheme
 * only when the user asks for it.
 */
@implementation AIURLHandlerPlugin

- (void)installPlugin
{
	preferences = [(AIURLHandlerAdvancedPreferences *)[AIURLHandlerAdvancedPreferences preferencePaneForPlugin:self] retain];
	
	[self checkHandledSchemes];
	
	[[NSNotificationCenter defaultCenter] addObserver:self
											 selector:@selector(handleURL:)
												 name:AIURLHandleNotification
											   object:nil];
}

- (void)uninstallPlugin
{
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	
	[preferences release];
}

#pragma mark Scheme enforcement
/*!
 * @brief Make Fadim the default application for irc:// and ircs://
 */
- (void)setAdiumAsDefault
{
	for (NSString *scheme in self.uniqueSchemes) {
		[self setDefaultForScheme:scheme toBundleID:[[NSBundle mainBundle] bundleIdentifier]];
	}
}

/*!
 * @brief Check our handled schemes
 *
 * Fadim becomes the default IRC application only when the user asks for it in the preferences,
 * once or on every launch. It never takes a scheme over on its own: other IRC clients, Adium
 * among them, keep the defaults the user gave them.
 */
- (void)checkHandledSchemes
{
	if ([[adium.preferenceController preferenceForKey:PREF_KEY_ENFORCE_DEFAULT
	                                            group:GROUP_URL_HANDLING] boolValue]) {
		[self setAdiumAsDefault];
	}
}

#pragma mark Schemes
- (NSString *)serviceIDForScheme:(NSString *)scheme
{
	return [self.uniqueSchemes containsObject:scheme.lowercaseString] ? @"IRC" : nil;
}

- (NSArray *)uniqueSchemes
{
	return [NSArray arrayWithObjects:@"irc", @"ircs", nil];
}

#pragma mark Default Bundle
- (void)setDefaultForScheme:(NSString *)scheme toBundleID:(NSString *)bundleID
{
	LSSetDefaultHandlerForURLScheme((CFStringRef)scheme, (CFStringRef)bundleID);
	[preferences refreshTable];
}

- (NSString *)defaultApplicationBundleIDForScheme:(NSString *)scheme
{
	return [[(NSString *)LSCopyDefaultHandlerForURLScheme((CFStringRef)scheme) autorelease] lowercaseString];
}

#pragma mark URL Handling
/*!
 * @brief The IRC account for a link's server: a connected one if there is one, else the first that matches
 */
- (ESIRCAccount *)accountForLink:(FDIRCLink *)link
{
	ESIRCAccount *match = nil;
	for (AIAccount *account in adium.accountController.accounts) {
		if (![account isKindOfClass:[ESIRCAccount class]]) continue;
		if ([account.host caseInsensitiveCompare:link.host] != NSOrderedSame) continue;
		if (link.port && account.port != link.port) continue;
		if (account.online) return (ESIRCAccount *)account;
		if (!match) match = (ESIRCAccount *)account;
	}
	return match;
}

/*!
 * @brief Handle a URL notification
 *
 * @param notification An NSNotification whose -object is the NSString of a URL.
 */
- (void)handleURL:(NSNotification *)notification
{
	FDIRCLink *link = [FDIRCLink linkWithURL:[NSURL URLWithString:notification.object]];
	if (!link) {
		NSBeep();
		return;
	}
	
	ESIRCAccount *account = [self accountForLink:link];
	if (!account) {
		AITemporaryIRCAccountWindowController *controller = [[AITemporaryIRCAccountWindowController alloc] initWithLink:link];
		[controller show];
	} else if (link.target) {
		[account openLinkTarget:link.target isNick:link.targetIsNick key:link.key];
	} else if (!account.online) {
		[account setPreference:[NSNumber numberWithBool:YES] forKey:@"Online" group:GROUP_ACCOUNT_STATUS];
	}
}

@end
