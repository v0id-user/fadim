/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

// Built with manual reference counting in the app and with ARC in the unit tests,
// so it uses only autoreleased objects.

#import "FDLogRetention.h"

static NSArray *FDContents(NSFileManager *manager, NSString *folder)
{
	return [manager contentsOfDirectoryAtPath:folder error:NULL] ?: @[];
}

static BOOL FDIsFolder(NSFileManager *manager, NSString *path)
{
	BOOL folder = NO;
	return [manager fileExistsAtPath:path isDirectory:&folder] && folder;
}

static NSDate *FDModified(NSFileManager *manager, NSString *path)
{
	return [[manager attributesOfItemAtPath:path error:NULL] fileModificationDate] ?: [NSDate distantFuture];
}

NSSet<NSString *> *FDDeleteLogsOlderThan(NSString *logsFolder, NSDate *cutoff, NSSet<NSString *> *keepPaths)
{
	NSFileManager *manager = [NSFileManager defaultManager];
	NSMutableSet *deleted = [NSMutableSet set];

	for (NSString *accountName in FDContents(manager, logsFolder)) {
		NSString *account = [logsFolder stringByAppendingPathComponent:accountName];
		if (!FDIsFolder(manager, account)) continue;

		for (NSString *chatName in FDContents(manager, account)) {
			NSString *chat = [account stringByAppendingPathComponent:chatName];
			if (!FDIsFolder(manager, chat)) continue;

			for (NSString *logName in FDContents(manager, chat)) {
				NSString *log = [chat stringByAppendingPathComponent:logName];
				if (![[logName pathExtension] isEqualToString:@"chatlog"] || !FDIsFolder(manager, log)) continue;

				// The folder's own date does not change when a file in it grows, so look at each file.
				NSMutableSet *files = [NSMutableSet set];
				BOOL expired = YES;
				for (NSString *fileName in FDContents(manager, log)) {
					NSString *file = [log stringByAppendingPathComponent:fileName];
					[files addObject:file];
					if ([keepPaths containsObject:file] || [FDModified(manager, file) compare:cutoff] != NSOrderedAscending) {
						expired = NO;
						break;
					}
				}
				if (expired && [FDModified(manager, log) compare:cutoff] == NSOrderedAscending &&
				    [manager removeItemAtPath:log error:NULL]) {
					[deleted unionSet:files];
				}
			}

			if (FDContents(manager, chat).count == 0) [manager removeItemAtPath:chat error:NULL];
		}
	}
	return deleted;
}
