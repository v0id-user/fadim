/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See the COPYING file at the top of the source tree.
 */

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/*!
 * One IRC protocol line: IRCv3 message tags, an optional source prefix, a command and its parameters.
 *
 * Parsing follows the IRCv3 message-tags specification: tag values are unescaped, a missing value and an
 * empty value both read as @"", and the last parameter may carry spaces when it is introduced by ':'.
 */
@interface FDIRCMessage : NSObject

@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *tags;
@property (nonatomic, copy, nullable) NSString *source;
@property (nonatomic, copy) NSString *command;
@property (nonatomic, copy) NSArray<NSString *> *params;

/// Parse one line without its CR LF. Returns nil for an empty or malformed line.
+ (nullable instancetype)messageWithLine:(NSString *)line;
+ (instancetype)messageWithCommand:(NSString *)command params:(NSArray<NSString *> *)params;

/// Serialize for sending. The last parameter gets a ':' when it needs one.
@property (nonatomic, readonly) NSString *line;

/// The nick, user and host parts of the source, for sources of the form nick!user@host.
@property (nonatomic, readonly, nullable) NSString *sourceNick;
@property (nonatomic, readonly, nullable) NSString *sourceUser;
@property (nonatomic, readonly, nullable) NSString *sourceHost;

/// The parameter at index, or nil when there are fewer parameters.
- (nullable NSString *)paramAtIndex:(NSUInteger)index;
@property (nonatomic, readonly, nullable) NSString *lastParam;

/// The server-time tag as a date, or nil when absent or malformed.
@property (nonatomic, readonly, nullable) NSDate *serverTime;

+ (NSString *)escapedTagValue:(NSString *)value;
+ (NSString *)unescapedTagValue:(NSString *)value;

/// Parse an ISO 8601 timestamp of the form the server-time specification uses (2011-10-19T16:40:51.620Z).
+ (nullable NSDate *)dateFromServerTime:(NSString *)string;
+ (NSString *)serverTimeFromDate:(NSDate *)date;

@end

NS_ASSUME_NONNULL_END
