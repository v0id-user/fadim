/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDIRCServices.h"

NSString *const FDIRCHiddenSecret = @"••••••";

/// The service a message goes to, from its target: "NickServ", "NickServ@services.example.net" and
/// "NS" all name NickServ. Nil when the target is no service that takes passwords.
static NSString *FDServiceKind(NSString *target)
{
	NSString *name = target.lowercaseString;
	NSRange at = [name rangeOfString:@"@"];
	if (at.location != NSNotFound) name = [name substringToIndex:at.location];
	// Q (QuakeNet), X (Undernet), AuthServ (GameSurge) and UserServ log people in the way NickServ does.
	if ([@[@"nickserv", @"ns", @"q", @"x", @"authserv", @"userserv"] containsObject:name]) return @"nick";
	if ([@[@"chanserv", @"cs"] containsObject:name]) return @"chan";
	return nil;
}

/// The words of text, split on single spaces so that joining them gives the text back.
static NSMutableArray<NSString *> *FDWordsOf(NSString *text)
{
	return [[text componentsSeparatedByString:@" "] mutableCopy];
}

/// Hide every non-empty word from index start on; YES when one was hidden.
static BOOL FDHideFrom(NSMutableArray<NSString *> *words, NSUInteger start)
{
	BOOL hid = NO;
	NSUInteger seen = 0;
	for (NSUInteger index = 0; index < words.count; index++) {
		if (!words[index].length) continue;
		if (seen++ < start) continue;
		words[index] = FDIRCHiddenSecret;
		hid = YES;
	}
	return hid;
}

NSString *FDIRCServicesTextHidingSecrets(NSString *target, NSString *text)
{
	NSString *kind = FDServiceKind(target);
	if (!kind || !text.length) return nil;

	NSMutableArray<NSString *> *words = FDWordsOf(text);
	NSArray<NSString *> *filled = [words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
	if (!filled.count) return nil;
	NSString *command = filled[0].lowercaseString;
	BOOL hid = NO;

	if ([kind isEqualToString:@"nick"]) {
		if ([@[@"identify", @"id", @"login", @"auth", @"register", @"passwd", @"setpass"] containsObject:command]) {
			// IDENTIFY [account] <password>; REGISTER <password> [email]; AUTH <account> <password>
			hid = FDHideFrom(words, 1);
		} else if ([@[@"ghost", @"recover", @"release", @"regain", @"drop"] containsObject:command]) {
			// GHOST <nick> [password]
			hid = FDHideFrom(words, 2);
		} else if ([command isEqualToString:@"set"] || [command isEqualToString:@"saset"]) {
			// SET PASSWORD <password>; SASET <account> PASSWORD <password>
			for (NSUInteger index = 1; index < filled.count; index++) {
				NSString *word = filled[index].lowercaseString;
				if ([word isEqualToString:@"password"] || [word isEqualToString:@"pass"]) {
					hid = FDHideFrom(words, index + 1);
					break;
				}
			}
		}
	} else if ([command isEqualToString:@"identify"]) {
		// ChanServ IDENTIFY <#channel> <password>
		hid = FDHideFrom(words, 2);
	}
	return hid ? [words componentsJoinedByString:@" "] : nil;
}

NSString *FDIRCLineHidingSecrets(NSString *line)
{
	// Tags and the source prefix pass through unchanged.
	NSUInteger start = 0;
	for (NSString *lead in @[@"@", @":"]) {
		if (start < line.length && [line characterAtIndex:start] == [lead characterAtIndex:0]) {
			NSRange space = [line rangeOfString:@" " options:0 range:NSMakeRange(start, line.length - start)];
			if (space.location == NSNotFound) return line;
			start = NSMaxRange(space);
		}
	}
	NSString *head = [line substringToIndex:start];
	NSString *body = [line substringFromIndex:start];
	NSRange space = [body rangeOfString:@" "];
	if (space.location == NSNotFound) return line;
	NSString *command = [body substringToIndex:space.location];
	NSString *rest = [body substringFromIndex:NSMaxRange(space)];
	NSString *upper = command.uppercaseString;

	if ([upper isEqualToString:@"PASS"] || [upper isEqualToString:@"AUTHENTICATE"]) {
		return [NSString stringWithFormat:@"%@%@ %@", head, command, FDIRCHiddenSecret];
	}
	if ([upper isEqualToString:@"OPER"]) {
		NSMutableArray *words = FDWordsOf(rest);
		return FDHideFrom(words, 1) ? [NSString stringWithFormat:@"%@%@ %@", head, command, [words componentsJoinedByString:@" "]] : line;
	}
	if ([upper isEqualToString:@"PRIVMSG"] || [upper isEqualToString:@"NOTICE"]) {
		NSRange colon = [rest rangeOfString:@" :"];
		if (colon.location == NSNotFound) return line;
		NSString *target = [rest substringToIndex:colon.location];
		NSString *hidden = FDIRCServicesTextHidingSecrets(target, [rest substringFromIndex:NSMaxRange(colon)]);
		return hidden ? [NSString stringWithFormat:@"%@%@ %@ :%@", head, command, target, hidden] : line;
	}
	// A services alias sent as a command: "NS IDENTIFY <password>", "NICKSERV :IDENTIFY <password>".
	NSString *text = [rest hasPrefix:@":"] ? [rest substringFromIndex:1] : rest;
	NSString *hidden = FDIRCServicesTextHidingSecrets(command, text);
	return hidden ? [NSString stringWithFormat:@"%@%@ %@%@", head, command, [rest hasPrefix:@":"] ? @":" : @"", hidden] : line;
}
