/* 
 * Adium is the legal property of its developers, whose names are listed in the copyright file included
 * with this source distribution.
 * 
 * This program is free software; you can redistribute it and/or modify it under the terms of the GNU
 * General Public License as published by the Free Software Foundation; either version 2 of the License,
 * or (at your option) any later version.
 * 
 * This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
 * the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General
 * Public License for more details.
 * 
 * You should have received a copy of the GNU General Public License along with this program; if not,
 * write to the Free Software Foundation, Inc., 59 Temple Place - Suite 330, Boston, MA  02111-1307, USA.
 */

#import "AdiumApplescriptRunner.h"

// osascript runs this with argv = {script path, handler name or "", arguments...}. The arguments reach the
// script as a list, never as source text, and the handler name is checked to be a plain identifier first.
static NSString *const FDCallHandler =
	@"on run argv\n"
	@"set theScript to load script (POSIX file (item 1 of argv))\n"
	@"set theHandler to item 2 of argv\n"
	@"if (count of argv) > 2 then\n"
	@"set theArguments to items 3 thru -1 of argv\n"
	@"else\n"
	@"set theArguments to {}\n"
	@"end if\n"
	@"if theHandler is \"\" then return run theScript\n"
	@"set theCall to theHandler & \"(\"\n"
	@"repeat with i from 1 to count of theArguments\n"
	@"if i > 1 then set theCall to theCall & \", \"\n"
	@"set theCall to theCall & \"item \" & i & \" of a\"\n"
	@"end repeat\n"
	@"set theCall to theCall & \")\"\n"
	@"return run script (\"on run {s, a}\" & return & \"tell s to \" & theCall & return & \"end run\") with parameters {theScript, theArguments}\n"
	@"end run";

@implementation AdiumApplescriptRunner

- (void)runApplescriptAtPath:(NSString *)path function:(NSString *)function arguments:(NSArray *)arguments notifyingTarget:(id)target selector:(SEL)selector userInfo:(id)userInfo
{
	void (^finish)(NSString *) = ^(NSString *result) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (target && selector) [target performSelector:selector withObject:userInfo withObject:result];
		});
	};

	NSString *handler = function ?: @"";
	NSCharacterSet *identifier = [NSCharacterSet characterSetWithCharactersInString:
								  @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"];
	if (!path || [handler rangeOfCharacterFromSet:[identifier invertedSet]].location != NSNotFound) {
		NSLog(@"Not running AppleScript %@ with handler %@", path, handler);
		finish(nil);
		return;
	}

	NSMutableArray *taskArguments = [NSMutableArray array];
	for (NSString *line in [FDCallHandler componentsSeparatedByString:@"\n"]) {
		[taskArguments addObject:@"-e"];
		[taskArguments addObject:line];
	}
	[taskArguments addObject:path];
	[taskArguments addObject:handler];
	for (id argument in arguments) [taskArguments addObject:[argument description]];

	NSTask *task = [[[NSTask alloc] init] autorelease];
	NSPipe *output = [NSPipe pipe];
	NSPipe *errors = [NSPipe pipe];
	[task setExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/osascript"]];
	[task setArguments:taskArguments];
	[task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
	[task setStandardOutput:output];
	[task setStandardError:errors];

	NSError *error = nil;
	if (![task launchAndReturnError:&error]) {
		NSLog(@"Could not run AppleScript %@: %@", path, error);
		finish(nil);
		return;
	}

	// Read both outputs to the end at the same time, so neither can fill its pipe and stall the script.
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_async(queue, ^{
		__block NSData *errorData = nil;
		dispatch_group_t reading = dispatch_group_create();
		dispatch_group_async(reading, queue, ^{
			errorData = [[[errors fileHandleForReading] readDataToEndOfFile] retain];
		});
		NSData *data = [[output fileHandleForReading] readDataToEndOfFile];
		dispatch_group_wait(reading, DISPATCH_TIME_FOREVER);
		dispatch_release(reading);
		[task waitUntilExit];

		NSString *result = nil;
		if ([task terminationStatus] == 0) {
			result = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
			if ([result hasSuffix:@"\n"]) result = [result substringToIndex:[result length] - 1];
		} else {
			NSString *message = [[[NSString alloc] initWithData:errorData encoding:NSUTF8StringEncoding] autorelease];
			NSLog(@"AppleScript %@ failed with status %d: %@", path, [task terminationStatus], message);
		}
		[errorData release];
		finish(result);
	});
}

@end
