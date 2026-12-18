/*
 * Fadim is distributed under the GNU General Public License, version 2 or later.
 * See the COPYING file included with this source distribution.
 */

#import <Cocoa/Cocoa.h>

@class ESIRCAccount;

NS_ASSUME_NONNULL_BEGIN

/// The server's channel list (LIST), one window per account: search, sort and join.
@interface FDIRCChannelListWindowController : NSWindowController

+ (instancetype)controllerForAccount:(ESIRCAccount *)account;

/// Clear the list and show that a new LIST is running.
- (void)beginLoading;
/// Add channels from the server; each entry has "channel", "users" and "topic".
- (void)addEntries:(NSArray<NSDictionary *> *)entries complete:(BOOL)complete;

@end

NS_ASSUME_NONNULL_END
