/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDAdiumImport.h"
#import "FDIRCServices.h"
#import <stdio.h>

/// Adium's service identifiers for IRC accounts, from its libpurple and older libgaim builds.
static NSSet<NSString *> *FDAdiumIRCServiceIDs(void)
{
	return [NSSet setWithObjects:@"libpurple-IRC", @"libgaim-IRC", @"IRC-LIBGAIM", @"IRC", nil];
}

/// The account preferences the import takes, by the class their values must have.
static NSDictionary<NSString *, Class> *FDAdiumImportedPreferences(void)
{
	return @{
		@"Connect Host": [NSString class],
		@"Connect Port": [NSNumber class],
		@"IRC:Use SSL": [NSNumber class],
		@"IRC:Username": [NSString class],
		@"IRC:Realname": [NSString class],
		@"IRC:Encoding": [NSNumber class],
		@"IRC:Quit Message": [NSString class],
		@"IRC:Answer CTCP VERSION": [NSNumber class],
		@"IRC:Answer CTCP TIME": [NSNumber class],
		@"IRC:Commands": [NSString class],
	};
}

/// Whether a connect command, as typed in an account's settings, sends a password: an IDENTIFY or
/// the like to a network service, or PASS, OPER or AUTHENTICATE sent as they are.
static BOOL FDAdiumImportCommandSendsPassword(NSString *command)
{
	NSString *line = [command stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	if ([line hasPrefix:@"/"]) line = [line substringFromIndex:1];
	NSRange space = [line rangeOfString:@" "];
	if (space.location == NSNotFound) return NO;
	NSString *verb = [line substringToIndex:space.location].lowercaseString;
	NSString *rest = [[line substringFromIndex:NSMaxRange(space)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	if ([@[@"msg", @"privmsg", @"query", @"notice"] containsObject:verb]) {
		NSRange gap = [rest rangeOfString:@" "];
		if (gap.location == NSNotFound) return NO;
		return FDIRCServicesTextHidingSecrets([rest substringToIndex:gap.location], [rest substringFromIndex:NSMaxRange(gap)]) != nil;
	}
	// "/quote PASS x" and "/raw ..." send the rest as it is; anything else goes as a command of its own
	// ("/ns identify x" is NS IDENTIFY x).
	NSString *raw = [@[@"quote", @"raw"] containsObject:verb] ? rest : line;
	return ![FDIRCLineHidingSecrets(raw) isEqualToString:raw];
}

@implementation FDAdiumImportAccount

- (instancetype)initWithUID:(NSString *)UID preferences:(NSDictionary *)saved
{
	if ((self = [super init])) {
		_UID = [UID copy];
		NSMutableDictionary *preferences = [NSMutableDictionary dictionary];
		[FDAdiumImportedPreferences() enumerateKeysAndObjectsUsingBlock:^(NSString *key, Class kind, BOOL *stop) {
			id value = saved[key];
			if ([value isKindOfClass:kind]) preferences[key] = value;
		}];
		NSString *commands = preferences[@"IRC:Commands"];
		if (commands) {
			NSMutableArray *kept = [NSMutableArray array];
			for (NSString *command in [commands componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
				if (FDAdiumImportCommandSendsPassword(command)) _commandsLeftOut++;
				else [kept addObject:command];
			}
			preferences[@"IRC:Commands"] = [kept componentsJoinedByString:@"\n"];
		}
		_host = preferences[@"Connect Host"];
		_preferences = [preferences copy];
	}
	return self;
}

@end

@implementation FDAdiumImport

+ (NSString *)defaultProfilePath
{
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Adium 2.0/Users/Default"];
}

/// Adium's account preferences, by account: one AccountPrefs.plist, or a file per account in the
/// Accounts folder of older versions.
static NSDictionary *FDAdiumAccountPreferences(NSString *profile)
{
	NSDictionary *all = [NSDictionary dictionaryWithContentsOfFile:[profile stringByAppendingPathComponent:@"AccountPrefs.plist"]];
	if (all) return all;
	NSMutableDictionary *found = [NSMutableDictionary dictionary];
	NSString *folder = [profile stringByAppendingPathComponent:@"Accounts"];
	for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]) {
		if (![file.pathExtension isEqualToString:@"plist"]) continue;
		NSDictionary *one = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:file]];
		if (one) found[file.stringByDeletingPathExtension] = one;
	}
	return found;
}

/// Whether the path is a symbolic link, which the import never follows.
static BOOL FDIsLink(NSString *path)
{
	NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
	return [attributes.fileType isEqualToString:NSFileTypeSymbolicLink];
}

- (instancetype)initWithProfile:(NSString *)profilePath
{
	if (!(self = [super init])) return nil;
	_profilePath = [profilePath copy];
	NSFileManager *files = NSFileManager.defaultManager;

	NSMutableArray *accounts = [NSMutableArray array];
	NSDictionary *list = [NSDictionary dictionaryWithContentsOfFile:[profilePath stringByAppendingPathComponent:@"Accounts.plist"]];
	NSDictionary *preferences = FDAdiumAccountPreferences(profilePath);
	for (NSDictionary *entry in [list[@"Accounts"] isKindOfClass:[NSArray class]] ? list[@"Accounts"] : @[]) {
		if (![entry isKindOfClass:[NSDictionary class]]) continue;
		NSString *type = entry[@"Type"], *UID = entry[@"UID"], *objectID = [entry[@"ObjectID"] description];
		if (![type isKindOfClass:[NSString class]] || ![FDAdiumIRCServiceIDs() containsObject:type]) continue;
		if (![UID isKindOfClass:[NSString class]] || !UID.length) continue;
		NSDictionary *saved = objectID ? preferences[objectID] : nil;
		[accounts addObject:[[FDAdiumImportAccount alloc] initWithUID:UID preferences:[saved isKindOfClass:[NSDictionary class]] ? saved : @{}]];
	}
	_accounts = [accounts copy];

	NSMutableArray *transcripts = [NSMutableArray array];
	NSString *logs = [profilePath stringByAppendingPathComponent:@"Logs"];
	if (!FDIsLink(logs)) {
		for (NSString *account in [[files contentsOfDirectoryAtPath:logs error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
			NSString *accountFolder = [logs stringByAppendingPathComponent:account];
			if (![account hasPrefix:@"IRC."] || FDIsLink(accountFolder)) continue;
			for (NSString *chat in [[files contentsOfDirectoryAtPath:accountFolder error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
				NSString *chatFolder = [accountFolder stringByAppendingPathComponent:chat];
				if ([chat hasPrefix:@"."] || FDIsLink(chatFolder)) continue;
				for (NSString *log in [[files contentsOfDirectoryAtPath:chatFolder error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
					if ([log hasPrefix:@"."] || FDIsLink([chatFolder stringByAppendingPathComponent:log])) continue;
					[transcripts addObject:[NSString pathWithComponents:@[account, chat, log]]];
				}
			}
		}
	}
	_transcripts = [transcripts copy];

	if (!list && !_transcripts.count) return nil;
	return self;
}

/// Copies one file or folder into place without replacing anything there. Adds the files it wrote
/// to `written`.
static BOOL FDCopyKeeping(NSString *from, NSString *to, NSUInteger *written, NSError **error)
{
	NSFileManager *files = NSFileManager.defaultManager;
	if (FDIsLink(from)) return YES;
	BOOL folder = NO;
	if (![files fileExistsAtPath:from isDirectory:&folder]) return YES;
	if (folder) {
		BOOL there = NO;
		if (![files fileExistsAtPath:to isDirectory:&there]) {
			if (![files createDirectoryAtPath:to withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:error]) return NO;
		} else if (!there) {
			return YES;
		}
		for (NSString *name in [files contentsOfDirectoryAtPath:from error:NULL]) {
			if (!FDCopyKeeping([from stringByAppendingPathComponent:name], [to stringByAppendingPathComponent:name], written, error)) return NO;
		}
		return YES;
	}
	if ([files fileExistsAtPath:to]) return YES;
	NSData *data = [NSData dataWithContentsOfFile:from options:0 error:error];
	if (!data) return NO;
	// Written under a passing name beside it, then moved into place unless a file is there by then.
	NSString *passing = [to.stringByDeletingLastPathComponent stringByAppendingPathComponent:
		[NSString stringWithFormat:@".%@.import-%@", to.lastPathComponent, NSUUID.UUID.UUIDString]];
	NSDate *changed = [files attributesOfItemAtPath:from error:NULL].fileModificationDate;
	BOOL placed = [files createFileAtPath:passing contents:data attributes:@{NSFilePosixPermissions: @0600}];
	if (placed && changed) [files setAttributes:@{NSFileModificationDate: changed} ofItemAtPath:passing error:NULL];
	int moved = placed ? renamex_np(passing.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) : -1;
	int cause = errno;
	if (placed && moved != 0) [files removeItemAtPath:passing error:NULL];
	if (placed && moved != 0 && cause == EEXIST) return YES;
	if (moved != 0) {
		if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:placed ? cause : EIO userInfo:@{NSFilePathErrorKey: to}];
		return NO;
	}
	(*written)++;
	return YES;
}

- (BOOL)copyTranscriptsTo:(NSString *)logsFolder copied:(NSUInteger *)copied skipped:(NSUInteger *)skipped error:(NSError **)error
{
	NSString *logs = [self.profilePath stringByAppendingPathComponent:@"Logs"];
	NSUInteger gained = 0, already = 0;
	BOOL ok = YES;
	for (NSString *transcript in self.transcripts) {
		NSString *to = [logsFolder stringByAppendingPathComponent:transcript];
		// The account and chat folders above it are private too.
		NSString *parent = to.stringByDeletingLastPathComponent;
		NSUInteger written = 0;
		ok = [NSFileManager.defaultManager createDirectoryAtPath:parent withIntermediateDirectories:YES
		                                              attributes:@{NSFilePosixPermissions: @0700} error:error]
		     && FDCopyKeeping([logs stringByAppendingPathComponent:transcript], to, &written, error);
		if (written) gained++;
		else if (ok) already++;
		if (!ok) break;
	}
	if (copied) *copied = gained;
	if (skipped) *skipped = already;
	return ok;
}

@end
