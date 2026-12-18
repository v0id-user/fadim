/*
 * Fadim is distributed under the GNU General Public License, version 2 or later.
 * See the COPYING file included with this source distribution.
 */

#import "FDIRCCertificateTrust.h"
#import "FDIRCConnection.h"
#import <SecurityInterface/SFCertificatePanel.h>

@implementation FDIRCCertificateTrust

+ (NSMutableSet<NSString *> *)openPrompts
{
	static NSMutableSet *prompts;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ prompts = [NSMutableSet set]; });
	return prompts;
}

+ (NSString *)displayFingerprint:(NSString *)fingerprint
{
	NSMutableArray *pairs = [NSMutableArray array];
	for (NSUInteger index = 0; index + 1 < fingerprint.length; index += 2) {
		[pairs addObject:[fingerprint substringWithRange:NSMakeRange(index, 2)].uppercaseString];
	}
	return [pairs componentsJoinedByString:@":"];
}

+ (void)askToTrust:(FDIRCTrustFailure *)failure accountName:(NSString *)accountName completion:(void (^)(BOOL))completion
{
	NSString *key = [NSString stringWithFormat:@"%@|%@", accountName, failure.fingerprint];
	if ([[self openPrompts] containsObject:key]) return;
	[[self openPrompts] addObject:key];

	// Ask after the current event finishes, so the disconnect is handled before the modal loop runs.
	dispatch_async(dispatch_get_main_queue(), ^{
		BOOL trust = [self runAlertForFailure:failure accountName:accountName];
		[[self openPrompts] removeObject:key];
		completion(trust);
	});
}

+ (BOOL)runAlertForFailure:(FDIRCTrustFailure *)failure accountName:(NSString *)accountName
{
	while (YES) {
		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleCritical;
		alert.messageText = [NSString stringWithFormat:AILocalizedString(@"Fadim can't verify the identity of the server \u201c%@\u201d.", nil), failure.host];
		alert.informativeText = [NSString stringWithFormat:AILocalizedString(@"%@\n\nThe account %@ was not connected. Someone may be pretending to be this server to read your messages and password.\n\nSHA-256 fingerprint:\n%@\n\nTrust this certificate only if you have confirmed this fingerprint with the server's operators. Fadim will remember it for this account and warn you again if the server presents a different certificate.", nil),
		                         failure.reason ?: @"", accountName, [self displayFingerprint:failure.fingerprint]];
		[alert addButtonWithTitle:AILocalizedString(@"Don't Connect", nil)];
		[alert addButtonWithTitle:AILocalizedString(@"Trust and Connect", nil)];
		if (failure.certificates.count) [alert addButtonWithTitle:AILocalizedString(@"Show Certificate", nil)];
		alert.buttons[0].keyEquivalent = @"\r";
		alert.buttons[1].keyEquivalent = @"";

		NSModalResponse response = [alert runModal];
		if (response == NSAlertFirstButtonReturn) return NO;
		if (response == NSAlertSecondButtonReturn) return YES;

		SFCertificatePanel *panel = [SFCertificatePanel sharedCertificatePanel];
		[panel runModalForCertificates:failure.certificates showGroup:YES];
	}
}

@end
