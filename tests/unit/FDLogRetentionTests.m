#import "FDTest.h"
#import "FDLogRetention.h"

static NSString *TemporaryLogs(void)
{
	NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
	return folder;
}

// Writes <logs>/IRC.me/<chat>/<name>.chatlog/<name>.xml, last changed daysAgo days ago.
static NSString *WriteLog(NSString *logs, NSString *chat, NSString *name, double daysAgo)
{
	NSFileManager *manager = [NSFileManager defaultManager];
	NSString *bundle = [[[logs stringByAppendingPathComponent:@"IRC.me"] stringByAppendingPathComponent:chat]
	                    stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"chatlog"]];
	NSString *file = [bundle stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"xml"]];
	[manager createDirectoryAtPath:bundle withIntermediateDirectories:YES attributes:nil error:NULL];
	[@"<chat/>" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL];
	NSDictionary *date = @{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-daysAgo * 86400]};
	[manager setAttributes:date ofItemAtPath:file error:NULL];
	[manager setAttributes:date ofItemAtPath:bundle error:NULL];
	return file;
}

FD_TEST(logsOlderThanTheCutoffAreDeleted)
{
	NSString *logs = TemporaryLogs();
	NSString *old = WriteLog(logs, @"#fadim", @"#fadim (2026-01-01)", 40);
	NSString *recent = WriteLog(logs, @"#fadim", @"#fadim (2026-12-01)", 3);
	NSSet *deleted = FDDeleteLogsOlderThan(logs, [NSDate dateWithTimeIntervalSinceNow:-30 * 86400], [NSSet set]);
	FDExpectEqualObjects(deleted, [NSSet setWithObject:old]);
	FDExpect(![[NSFileManager defaultManager] fileExistsAtPath:[old stringByDeletingLastPathComponent]]);
	FDExpect([[NSFileManager defaultManager] fileExistsAtPath:recent]);
	[[NSFileManager defaultManager] removeItemAtPath:logs error:NULL];
}

FD_TEST(aLogStillBeingWrittenIsKept)
{
	NSString *logs = TemporaryLogs();
	NSString *open = WriteLog(logs, @"peer", @"peer (2026-01-01)", 40);
	NSSet *deleted = FDDeleteLogsOlderThan(logs, [NSDate dateWithTimeIntervalSinceNow:-30 * 86400], [NSSet setWithObject:open]);
	FDExpectEqual(deleted.count, (NSUInteger)0);
	FDExpect([[NSFileManager defaultManager] fileExistsAtPath:open]);
	[[NSFileManager defaultManager] removeItemAtPath:logs error:NULL];
}

FD_TEST(aChatFolderLeftEmptyIsRemoved)
{
	NSString *logs = TemporaryLogs();
	WriteLog(logs, @"#old", @"#old (2026-01-01)", 400);
	NSSet *deleted = FDDeleteLogsOlderThan(logs, [NSDate dateWithTimeIntervalSinceNow:-365 * 86400], [NSSet set]);
	FDExpectEqual(deleted.count, (NSUInteger)1);
	FDExpect(![[NSFileManager defaultManager] fileExistsAtPath:[logs stringByAppendingPathComponent:@"IRC.me/#old"]]);
	FDExpect([[NSFileManager defaultManager] fileExistsAtPath:[logs stringByAppendingPathComponent:@"IRC.me"]]);
	[[NSFileManager defaultManager] removeItemAtPath:logs error:NULL];
}
