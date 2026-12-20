/*
 * Fadim is the legal property of its developers, whose names are listed in the copyright file included
 * with this source distribution.
 *
 * This program is free software; you can redistribute it and/or modify it under the terms of the GNU
 * General Public License as published by the Free Software Foundation; either version 2 of the License,
 * or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
 * the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General
 * Public License for more details.
 */

#import "AILogTextContent.h"

NSData *AILogCopyData(NSURL *logURL)
{
	NSString *path = logURL.path;
	BOOL isDirectory = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory]) return nil;
	if (isDirectory) {
		// A .chatlog bundle keeps its transcript in an XML file of the same name.
		path = [path stringByAppendingPathComponent:
				[[[path lastPathComponent] stringByDeletingPathExtension] stringByAppendingPathExtension:@"xml"]];
	}
	return [[NSData alloc] initWithContentsOfFile:path options:NSDataReadingUncached error:NULL];
}

static NSXMLDocument *copyTranscriptDocument(NSData *data)
{
	NSXMLDocument *document = [[NSXMLDocument alloc] initWithData:data options:NSXMLNodePreserveCDATA error:NULL];
	if (document) return document;

	// A transcript of a chat still open has no closing tag yet.
	NSMutableData *closed = [data mutableCopy];
	[closed appendData:[@"</chat>" dataUsingEncoding:NSUTF8StringEncoding]];
	document = [[NSXMLDocument alloc] initWithData:closed options:NSXMLNodePreserveCDATA error:NULL];
	[closed release];
	return document;
}

NSString *AILogCopyTextContent(NSData *logData)
{
	if (!logData.length) return nil;
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	NSString *result = nil;

	NSXMLDocument *document = copyTranscriptDocument(logData);
	if (document) {
		NSMutableArray *messages = [NSMutableArray array];
		for (NSXMLNode *child in [[document rootElement] children]) {
			if ([child.name isEqualToString:@"message"]) {
				[messages addObject:child.stringValue];
			}
		}
		if (messages.count) result = [[messages componentsJoinedByString:@" "] retain];
		[document release];
	}

	[pool release];
	return result;
}
