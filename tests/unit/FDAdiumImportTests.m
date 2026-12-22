#import "FDTest.h"
#import "FDAdiumImport.h"
#include <sys/stat.h>

/// A new empty folder for one test's synthetic Adium profile and Fadim logs.
static NSString *FDScratchFolder(NSString *name)
{
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"fadim-import-%@-%@", name, NSUUID.UUID.UUIDString]];
	[NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
	return path;
}

static void FDWrite(NSString *path, NSString *text)
{
	[NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
	[text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
}

/// Every file and folder under a path with its contents and modification date, to show it unchanged.
static NSDictionary *FDTreeState(NSString *root)
{
	NSMutableDictionary *state = [NSMutableDictionary dictionary];
	NSDirectoryEnumerator *walk = [NSFileManager.defaultManager enumeratorAtPath:root];
	for (NSString *relative in walk) {
		NSString *path = [root stringByAppendingPathComponent:relative];
		NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
		NSData *data = [attributes.fileType isEqualToString:NSFileTypeRegular] ? [NSData dataWithContentsOfFile:path] : NSData.data;
		state[relative] = @[attributes.fileType, attributes.fileModificationDate, @(attributes.filePosixPermissions), data];
	}
	return state;
}

static int FDPermissions(NSString *path)
{
	struct stat info;
	return lstat(path.fileSystemRepresentation, &info) == 0 ? (info.st_mode & 0777) : -1;
}

FD_TEST(ircAccountsComeWithTheirSettingsAndNoPasswords)
{
	NSString *profile = FDScratchFolder(@"accounts");
	[@{@"Accounts": @[
		@{@"Type": @"libpurple-IRC", @"Service": @"IRC", @"UID": @"fadimfan", @"ObjectID": @"4"},
		@{@"Type": @"libpurple-oscar-AIM", @"Service": @"AIM", @"UID": @"someone", @"ObjectID": @"5"},
		@{@"Type": @"libpurple-IRC", @"Service": @"IRC", @"UID": @"", @"ObjectID": @"6"},
		@{@"Type": @"IRC-LIBGAIM", @"Service": @"IRC", @"UID": @"oldnick", @"ObjectID": @7},
	], @"TopAccountID": @8} writeToFile:[profile stringByAppendingPathComponent:@"Accounts.plist"] atomically:NO];
	[@{
		@"4": @{@"Connect Host": @"irc.example.net", @"Connect Port": @6697, @"IRC:Use SSL": @YES,
		        @"IRC:Realname": @"A Fan", @"IRC:Encoding": @"not a number", @"Enabled": @YES,
		        @"Proxy Username": @"proxyuser", @"Some Other Setting": @"left behind",
		        @"IRC:Commands": @"/join #fadim\n/msg friend hello"},
		@"5": @{@"Connect Host": @"login.oscar.aol.com"},
		@"7": @{@"Connect Host": @"irc.old.example"},
	} writeToFile:[profile stringByAppendingPathComponent:@"AccountPrefs.plist"] atomically:NO];

	FDAdiumImport *import = [[FDAdiumImport alloc] initWithProfile:profile];
	FDExpectEqual(import.accounts.count, 2);
	FDAdiumImportAccount *fan = import.accounts.firstObject;
	FDExpectEqualObjects(fan.UID, @"fadimfan");
	FDExpectEqualObjects(fan.host, @"irc.example.net");
	NSDictionary *expected = @{@"Connect Host": @"irc.example.net", @"Connect Port": @6697, @"IRC:Use SSL": @YES,
	                           @"IRC:Realname": @"A Fan", @"IRC:Commands": @"/join #fadim\n/msg friend hello"};
	FDExpectEqualObjects(fan.preferences, expected);
	FDExpectEqualObjects(import.accounts.lastObject.UID, @"oldnick");
	FDExpectEqualObjects(import.accounts.lastObject.host, @"irc.old.example");
	FDExpectEqual(import.transcripts.count, 0);

	// Older Adium versions kept a file per account in an Accounts folder.
	NSString *older = FDScratchFolder(@"older");
	[@{@"Accounts": @[@{@"Type": @"libgaim-IRC", @"UID": @"veteran", @"ObjectID": @"2"}]}
		writeToFile:[older stringByAppendingPathComponent:@"Accounts.plist"] atomically:NO];
	[NSFileManager.defaultManager createDirectoryAtPath:[older stringByAppendingPathComponent:@"Accounts"] withIntermediateDirectories:YES attributes:nil error:NULL];
	[@{@"Connect Host": @"irc.veteran.example"} writeToFile:[older stringByAppendingPathComponent:@"Accounts/2.plist"] atomically:NO];
	FDExpectEqualObjects([[FDAdiumImport alloc] initWithProfile:older].accounts.firstObject.host, @"irc.veteran.example");

	FDExpect([[FDAdiumImport alloc] initWithProfile:FDScratchFolder(@"empty")] == nil);
	[NSFileManager.defaultManager removeItemAtPath:profile error:NULL];
	[NSFileManager.defaultManager removeItemAtPath:older error:NULL];
}

FD_TEST(connectCommandsThatSendPasswordsAreLeftOut)
{
	NSArray *secret = @[@"/msg NickServ IDENTIFY hunter2", @"/msg nickserv identify me hunter2", @"/privmsg Q AUTH me hunter2",
	                    @"/ns identify hunter2", @"/quote PASS hunter2", @"/raw OPER me hunter2", @"  /msg NS GHOST me hunter2"];
	NSArray *harmless = @[@"/join #fadim", @"/msg friend identify yourself", @"/mode me +x", @"/msg NickServ INFO me", @"", @"/away"];
	NSString *profile = FDScratchFolder(@"commands");
	[@{@"Accounts": @[@{@"Type": @"libpurple-IRC", @"Service": @"IRC", @"UID": @"fadimfan", @"ObjectID": @"4"}]}
		writeToFile:[profile stringByAppendingPathComponent:@"Accounts.plist"] atomically:NO];
	[@{@"4": @{@"IRC:Commands": [[secret arrayByAddingObjectsFromArray:harmless] componentsJoinedByString:@"\n"]}}
		writeToFile:[profile stringByAppendingPathComponent:@"AccountPrefs.plist"] atomically:NO];

	FDAdiumImportAccount *account = [[FDAdiumImport alloc] initWithProfile:profile].accounts.firstObject;
	FDExpectEqualObjects(account.preferences[@"IRC:Commands"], [harmless componentsJoinedByString:@"\n"]);
	FDExpectEqual(account.commandsLeftOut, secret.count);
	[NSFileManager.defaultManager removeItemAtPath:profile error:NULL];
}

FD_TEST(transcriptsAreCopiedPrivatelyWithoutTouchingAdiumOrReplacingFiles)
{
	NSString *profile = FDScratchFolder(@"logs");
	NSString *adiumLogs = [profile stringByAppendingPathComponent:@"Logs"];
	NSString *bundle = @"IRC.fadimfan/#fadim/#fadim (2010-03-01T10.00.00+0300).chatlog";
	FDWrite([adiumLogs stringByAppendingPathComponent:[bundle stringByAppendingPathComponent:@"#fadim (2010-03-01T10.00.00+0300).xml"]], @"<chat>march</chat>");
	FDWrite([adiumLogs stringByAppendingPathComponent:@"IRC.fadimfan/#fadim/#fadim (2010-04-01T10.00.00+0300).chatlog/#fadim (2010-04-01T10.00.00+0300).xml"], @"<chat>april from Adium</chat>");
	FDWrite([adiumLogs stringByAppendingPathComponent:@"IRC.fadimfan/friend/friend (2009-12-24).AdiumHTMLLog"], @"<div>old style</div>");
	FDWrite([adiumLogs stringByAppendingPathComponent:@"IRC.second/#other/#other (2011-05-05).chatlog/#other (2011-05-05).xml"], @"<chat>second</chat>");
	FDWrite([adiumLogs stringByAppendingPathComponent:@"AIM.someone/buddy/buddy (2008-01-01).chatlog/buddy.xml"], @"<chat>not irc</chat>");
	NSString *outside = FDScratchFolder(@"outside");
	FDWrite([outside stringByAppendingPathComponent:@"private.txt"], @"not a transcript");
	[NSFileManager.defaultManager createSymbolicLinkAtPath:[adiumLogs stringByAppendingPathComponent:@"IRC.fadimfan/#fadim/link.chatlog"]
	                                   withDestinationPath:outside error:NULL];
	[NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1267430400]}
	                               ofItemAtPath:[adiumLogs stringByAppendingPathComponent:[bundle stringByAppendingPathComponent:@"#fadim (2010-03-01T10.00.00+0300).xml"]] error:NULL];
	NSDictionary *before = FDTreeState(profile);

	// Fadim already has April's transcript, with its own text.
	NSString *fadimLogs = [FDScratchFolder(@"fadim") stringByAppendingPathComponent:@"Logs"];
	NSString *april = [fadimLogs stringByAppendingPathComponent:@"IRC.fadimfan/#fadim/#fadim (2010-04-01T10.00.00+0300).chatlog/#fadim (2010-04-01T10.00.00+0300).xml"];
	FDWrite(april, @"<chat>april in Fadim</chat>");

	FDAdiumImport *import = [[FDAdiumImport alloc] initWithProfile:profile];
	FDExpectEqualObjects(import.transcripts, (@[@"IRC.fadimfan/#fadim/#fadim (2010-03-01T10.00.00+0300).chatlog",
	                                           @"IRC.fadimfan/#fadim/#fadim (2010-04-01T10.00.00+0300).chatlog",
	                                           @"IRC.fadimfan/friend/friend (2009-12-24).AdiumHTMLLog",
	                                           @"IRC.second/#other/#other (2011-05-05).chatlog"]));
	NSUInteger copied = 99, skipped = 99;
	NSError *error = nil;
	FDExpect([import copyTranscriptsTo:fadimLogs copied:&copied skipped:&skipped error:&error]);
	FDExpect(error == nil);
	FDExpectEqual(copied, 3);
	FDExpectEqual(skipped, 1);

	NSString *march = [fadimLogs stringByAppendingPathComponent:[bundle stringByAppendingPathComponent:@"#fadim (2010-03-01T10.00.00+0300).xml"]];
	FDExpectEqualObjects([NSString stringWithContentsOfFile:march encoding:NSUTF8StringEncoding error:NULL], @"<chat>march</chat>");
	FDExpectEqualObjects([NSString stringWithContentsOfFile:april encoding:NSUTF8StringEncoding error:NULL], @"<chat>april in Fadim</chat>");
	FDExpectEqualObjects([[NSFileManager.defaultManager attributesOfItemAtPath:march error:NULL] fileModificationDate],
	                     [NSDate dateWithTimeIntervalSince1970:1267430400]);
	FDExpectEqual(FDPermissions(march), 0600);
	// Every folder the import makes is private: transcript, chat and account folders.
	FDExpectEqual(FDPermissions(march.stringByDeletingLastPathComponent), 0700);
	FDExpectEqual(FDPermissions([fadimLogs stringByAppendingPathComponent:@"IRC.fadimfan/friend"]), 0700);
	FDExpectEqual(FDPermissions([fadimLogs stringByAppendingPathComponent:@"IRC.second"]), 0700);
	FDExpectEqual(FDPermissions([fadimLogs stringByAppendingPathComponent:@"IRC.second/#other"]), 0700);
	FDExpectEqual(FDPermissions([fadimLogs stringByAppendingPathComponent:@"IRC.fadimfan/friend/friend (2009-12-24).AdiumHTMLLog"]), 0600);
	FDExpect(![NSFileManager.defaultManager fileExistsAtPath:[fadimLogs stringByAppendingPathComponent:@"AIM.someone"]]);
	FDExpect(![NSFileManager.defaultManager fileExistsAtPath:[fadimLogs stringByAppendingPathComponent:@"IRC.fadimfan/#fadim/link.chatlog"]]);
	FDExpectEqualObjects(FDTreeState(profile), before);
	// Files are written under a passing name and moved into place; none of those is left.
	for (NSString *path in [NSFileManager.defaultManager subpathsAtPath:fadimLogs]) {
		FDExpect(![path.lastPathComponent containsString:@".import-"]);
	}

	// A second import finds everything there.
	FDExpect([import copyTranscriptsTo:fadimLogs copied:&copied skipped:&skipped error:NULL]);
	FDExpectEqual(copied, 0);
	FDExpectEqual(skipped, 4);
	FDExpectEqualObjects(FDTreeState(profile), before);

	for (NSString *path in @[profile, fadimLogs.stringByDeletingLastPathComponent, outside]) {
		[NSFileManager.defaultManager removeItemAtPath:path error:NULL];
	}
}
