/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See the COPYING file at the top of the source tree.
 */

#import "FDIRCMessage.h"
#include <time.h>

@implementation FDIRCMessage

+ (instancetype)messageWithCommand:(NSString *)command params:(NSArray<NSString *> *)params
{
	FDIRCMessage *message = [[self alloc] init];
	message.command = command;
	message.params = params;
	return message;
}

- (instancetype)init
{
	if ((self = [super init])) {
		_tags = @{};
		_params = @[];
		_command = @"";
	}
	return self;
}

+ (nullable instancetype)messageWithLine:(NSString *)line
{
	NSUInteger length = line.length;
	NSUInteger index = 0;
	FDIRCMessage *message = [[self alloc] init];

	// Leading spaces are not valid, but some servers send them; skip rather than fail.
	while (index < length && [line characterAtIndex:index] == ' ') index++;

	if (index < length && [line characterAtIndex:index] == '@') {
		NSRange end = [line rangeOfString:@" " options:0 range:NSMakeRange(index, length - index)];
		if (end.location == NSNotFound) return nil;
		NSString *rawTags = [line substringWithRange:NSMakeRange(index + 1, end.location - index - 1)];
		NSMutableDictionary *tags = [NSMutableDictionary dictionary];
		for (NSString *pair in [rawTags componentsSeparatedByString:@";"]) {
			if (pair.length == 0) continue;
			NSRange equals = [pair rangeOfString:@"="];
			if (equals.location == NSNotFound) {
				tags[pair] = @"";
			} else {
				NSString *key = [pair substringToIndex:equals.location];
				if (key.length == 0) continue;
				tags[key] = [self unescapedTagValue:[pair substringFromIndex:equals.location + 1]];
			}
		}
		message.tags = tags;
		index = end.location;
		while (index < length && [line characterAtIndex:index] == ' ') index++;
	}

	if (index < length && [line characterAtIndex:index] == ':') {
		NSRange end = [line rangeOfString:@" " options:0 range:NSMakeRange(index, length - index)];
		if (end.location == NSNotFound) return nil;
		message.source = [line substringWithRange:NSMakeRange(index + 1, end.location - index - 1)];
		index = end.location;
		while (index < length && [line characterAtIndex:index] == ' ') index++;
	}

	NSMutableArray *parts = [NSMutableArray array];
	while (index < length) {
		if ([line characterAtIndex:index] == ':' && parts.count > 0) {
			[parts addObject:[line substringFromIndex:index + 1]];
			index = length;
			break;
		}
		NSRange end = [line rangeOfString:@" " options:0 range:NSMakeRange(index, length - index)];
		NSUInteger stop = (end.location == NSNotFound) ? length : end.location;
		[parts addObject:[line substringWithRange:NSMakeRange(index, stop - index)]];
		index = stop;
		while (index < length && [line characterAtIndex:index] == ' ') index++;
	}

	if (parts.count == 0) return nil;
	message.command = [parts[0] uppercaseString];
	message.params = [parts subarrayWithRange:NSMakeRange(1, parts.count - 1)];
	return message;
}

- (NSString *)line
{
	NSMutableString *line = [NSMutableString string];
	if (self.tags.count) {
		[line appendString:@"@"];
		NSArray *keys = [self.tags.allKeys sortedArrayUsingSelector:@selector(compare:)];
		BOOL first = YES;
		for (NSString *key in keys) {
			if (!first) [line appendString:@";"];
			first = NO;
			[line appendString:key];
			NSString *value = self.tags[key];
			if (value.length) {
				[line appendString:@"="];
				[line appendString:[FDIRCMessage escapedTagValue:value]];
			}
		}
		[line appendString:@" "];
	}
	if (self.source.length) {
		[line appendFormat:@":%@ ", self.source];
	}
	[line appendString:self.command];
	NSUInteger count = self.params.count;
	for (NSUInteger i = 0; i < count; i++) {
		NSString *param = self.params[i];
		// Line breaks would end the line early and let the rest run as a second command.
		param = [[param stringByReplacingOccurrencesOfString:@"\r" withString:@""] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
		[line appendString:@" "];
		BOOL last = (i == count - 1);
		if (last && (param.length == 0 || [param hasPrefix:@":"] || [param rangeOfString:@" "].location != NSNotFound)) {
			[line appendString:@":"];
		}
		[line appendString:param];
	}
	return line;
}

- (nullable NSString *)sourceNick
{
	NSString *source = self.source;
	if (!source) return nil;
	NSRange bang = [source rangeOfString:@"!"];
	if (bang.location != NSNotFound) return [source substringToIndex:bang.location];
	NSRange at = [source rangeOfString:@"@"];
	if (at.location != NSNotFound) return [source substringToIndex:at.location];
	return source;
}

- (nullable NSString *)sourceUser
{
	NSString *source = self.source;
	NSRange bang = [source rangeOfString:@"!"];
	if (!source || bang.location == NSNotFound) return nil;
	NSRange at = [source rangeOfString:@"@" options:0 range:NSMakeRange(bang.location, source.length - bang.location)];
	NSUInteger end = (at.location == NSNotFound) ? source.length : at.location;
	return [source substringWithRange:NSMakeRange(bang.location + 1, end - bang.location - 1)];
}

- (nullable NSString *)sourceHost
{
	NSString *source = self.source;
	NSRange at = [source rangeOfString:@"@" options:NSBackwardsSearch];
	if (!source || at.location == NSNotFound) return nil;
	return [source substringFromIndex:at.location + 1];
}

- (nullable NSString *)paramAtIndex:(NSUInteger)index
{
	return (index < self.params.count) ? self.params[index] : nil;
}

- (nullable NSString *)lastParam
{
	return self.params.lastObject;
}

- (nullable NSDate *)serverTime
{
	NSString *time = self.tags[@"time"];
	return time ? [FDIRCMessage dateFromServerTime:time] : nil;
}

- (NSString *)description
{
	return [NSString stringWithFormat:@"<%@ %@>", NSStringFromClass([self class]), self.line];
}

+ (NSString *)escapedTagValue:(NSString *)value
{
	NSMutableString *escaped = [NSMutableString stringWithCapacity:value.length];
	for (NSUInteger i = 0; i < value.length; i++) {
		unichar c = [value characterAtIndex:i];
		switch (c) {
			case ';': [escaped appendString:@"\\:"]; break;
			case ' ': [escaped appendString:@"\\s"]; break;
			case '\\': [escaped appendString:@"\\\\"]; break;
			case '\r': [escaped appendString:@"\\r"]; break;
			case '\n': [escaped appendString:@"\\n"]; break;
			default: [escaped appendFormat:@"%C", c]; break;
		}
	}
	return escaped;
}

+ (NSString *)unescapedTagValue:(NSString *)value
{
	if ([value rangeOfString:@"\\"].location == NSNotFound) return value;
	NSMutableString *unescaped = [NSMutableString stringWithCapacity:value.length];
	NSUInteger length = value.length;
	for (NSUInteger i = 0; i < length; i++) {
		unichar c = [value characterAtIndex:i];
		if (c != '\\') {
			[unescaped appendFormat:@"%C", c];
			continue;
		}
		if (i + 1 >= length) break; // A trailing backslash is dropped.
		unichar next = [value characterAtIndex:++i];
		switch (next) {
			case ':': [unescaped appendString:@";"]; break;
			case 's': [unescaped appendString:@" "]; break;
			case 'r': [unescaped appendString:@"\r"]; break;
			case 'n': [unescaped appendString:@"\n"]; break;
			default: [unescaped appendFormat:@"%C", next]; break;
		}
	}
	return unescaped;
}

+ (nullable NSDate *)dateFromServerTime:(NSString *)string
{
	// YYYY-MM-DDThh:mm:ss[.sss]Z, parsed by hand: NSISO8601DateFormatter does not accept every
	// fraction length servers send, and this runs for every line of a history playback.
	const char *s = string.UTF8String;
	if (!s || strlen(s) < 20) return nil;
	struct tm tm = {0};
	int consumed = 0;
	if (sscanf(s, "%4d-%2d-%2dT%2d:%2d:%2d%n", &tm.tm_year, &tm.tm_mon, &tm.tm_mday,
	           &tm.tm_hour, &tm.tm_min, &tm.tm_sec, &consumed) != 6) return nil;
	tm.tm_year -= 1900;
	tm.tm_mon -= 1;
	double fraction = 0;
	const char *rest = s + consumed;
	if (*rest == '.') {
		double scale = 0.1;
		rest++;
		while (*rest >= '0' && *rest <= '9') {
			fraction += (*rest - '0') * scale;
			scale /= 10;
			rest++;
		}
	}
	if (*rest != 'Z') return nil;
	time_t seconds = timegm(&tm);
	if (seconds == (time_t)-1) return nil;
	return [NSDate dateWithTimeIntervalSince1970:(double)seconds + fraction];
}

+ (NSString *)serverTimeFromDate:(NSDate *)date
{
	NSTimeInterval interval = date.timeIntervalSince1970;
	time_t seconds = (time_t)floor(interval);
	int millis = (int)llround((interval - (double)seconds) * 1000.0);
	if (millis >= 1000) { seconds += 1; millis -= 1000; }
	struct tm tm;
	gmtime_r(&seconds, &tm);
	return [NSString stringWithFormat:@"%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", tm.tm_year + 1900, tm.tm_mon + 1,
	        tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec, millis];
}

@end
