/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See the COPYING file at the top of the source tree.
 */

#import "FDIRCLink.h"

@interface FDIRCLink ()
@property (readwrite, nonatomic) NSString *host;
@property (readwrite, nonatomic) NSInteger port;
@property (readwrite, nonatomic) BOOL useTLS;
@property (readwrite, nonatomic, nullable) NSString *target;
@property (readwrite, nonatomic) BOOL targetIsNick;
@property (readwrite, nonatomic, nullable) NSString *key;
@end

// Space, comma, BEL, CR, LF and NUL can't appear in a channel name, nick or key on the wire.
static BOOL FDIsWireSafe(NSString *string)
{
	static NSCharacterSet *forbidden;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSMutableCharacterSet *set = [NSMutableCharacterSet controlCharacterSet];
		[set formUnionWithCharacterSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
		[set addCharactersInString:@","];
		forbidden = [set copy];
	});
	return [string rangeOfCharacterFromSet:forbidden].location == NSNotFound;
}

static NSString *FDKeyFromQuery(NSString *query)
{
	for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
		if ([pair.lowercaseString hasPrefix:@"key="]) return [pair substringFromIndex:4];
	}
	return query;
}

@implementation FDIRCLink

+ (nullable instancetype)linkWithURL:(nullable NSURL *)url
{
	NSString *scheme = url.scheme.lowercaseString;
	if (![scheme isEqualToString:@"irc"] && ![scheme isEqualToString:@"ircs"]) return nil;
	if (!url.host.length) return nil;
	NSInteger port = url.port.integerValue;
	if (port < 0 || port > 65535) return nil;

	FDIRCLink *link = [[FDIRCLink alloc] init];
	link.host = url.host;
	link.port = port;
	link.useTLS = [scheme isEqualToString:@"ircs"];

	// A raw # starts a URL fragment, so irc://host/#fadim?key arrives as the fragment "fadim?key".
	NSString *target = [url.path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
	NSString *query = url.query;
	if (!target.length && url.fragment.length) {
		NSString *fragment = url.fragment;
		NSRange question = [fragment rangeOfString:@"?"];
		if (question.location != NSNotFound) {
			query = [fragment substringFromIndex:NSMaxRange(question)];
			fragment = [fragment substringToIndex:question.location];
		}
		target = [@"#" stringByAppendingString:fragment.stringByRemovingPercentEncoding ?: @""];
	}

	if (query.length) {
		NSString *key = FDKeyFromQuery(query).stringByRemovingPercentEncoding;
		if (!key || !FDIsWireSafe(key)) return nil;
		if (key.length) link.key = key;
	}

	NSArray<NSString *> *parts = [target componentsSeparatedByString:@","];
	NSString *name = parts.firstObject;
	if (!name.length || [name isEqualToString:@"#"]) return link;
	for (NSString *flag in [parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]) {
		NSString *lower = flag.lowercaseString;
		if ([lower isEqualToString:@"isnick"] || [lower isEqualToString:@"isuser"]) link.targetIsNick = YES;
	}
	if (!FDIsWireSafe(name) || [name hasPrefix:@":"]) return nil;
	if (!link.targetIsNick && ![[NSCharacterSet characterSetWithCharactersInString:@"#&+!"] characterIsMember:[name characterAtIndex:0]]) {
		name = [@"#" stringByAppendingString:name];
	}
	link.target = name;
	return link;
}

@end
