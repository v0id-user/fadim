/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See the COPYING file at the top of the source tree.
 */

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/*!
 * An irc:// or ircs:// link, read the way draft-butcher-irc-url and other IRC clients read it:
 * irc://host[:port]/[target][,isnick][?key]. A target without a channel prefix is a channel, so
 * irc://example.org/fadim names #fadim. A link that names something no IRC server could accept
 * (spaces, commas or control characters in the target or key) is refused as a whole.
 */
@interface FDIRCLink : NSObject

/// nil when the URL is not an irc or ircs link, has no host, or names an impossible target or key.
+ (nullable instancetype)linkWithURL:(nullable NSURL *)url;

@property (readonly, nonatomic) NSString *host;
/// 0 when the link names no port.
@property (readonly, nonatomic) NSInteger port;
/// YES for ircs:// links.
@property (readonly, nonatomic) BOOL useTLS;
/// A channel with its prefix, or a nick when targetIsNick is set; nil when the link names only a server.
@property (readonly, nonatomic, nullable) NSString *target;
@property (readonly, nonatomic) BOOL targetIsNick;
/// The channel key, from ?key or ?key=value.
@property (readonly, nonatomic, nullable) NSString *key;

@end

NS_ASSUME_NONNULL_END
