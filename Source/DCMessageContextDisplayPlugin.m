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

#import <Adium/AIContentControllerProtocol.h>
#import "DCMessageContextDisplayPlugin.h"
#import <AIUtilities/AIDictionaryAdditions.h>
#import <Adium/AIChat.h>
#import <Adium/AIContentContext.h>
#import <Adium/AIContentStatus.h>
#import <Adium/AIService.h>

//Old school
#import <Adium/AIListContact.h>
#import <AIUtilities/AIAttributedStringAdditions.h>
#import <Adium/AIAccountControllerProtocol.h>

//omg crawsslinkz
#import "AILoggerPlugin.h"

#import <Adium/AIXMLElement.h>
#import <AIUtilities/AIStringAdditions.h>
#import "unistd.h"
#import <AIUtilities/ISO8601DateFormatter.h>
#import <Adium/AIContactControllerProtocol.h>
#import <Adium/AIHTMLDecoder.h>

#define RESTORED_CHAT_CONTEXT_LINE_NUMBER 50

static DCMessageContextDisplayPlugin *sharedInstance = nil;

/**
 * @class DCMessageContextDisplayPlugin
 * @brief Component to display in-window message history
 *
 * The amount of history, and criteria of when to display history, are determined in the Advanced->Message History preferences.
 */
@interface DCMessageContextDisplayPlugin ()
- (void)preferencesChangedForGroup:(NSString *)group key:(NSString *)key
							object:(AIListObject *)object preferenceDict:(NSDictionary *)prefDict firstTime:(BOOL)firstTime;
- (NSArray *)contextForChat:(AIChat *)chat;
- (void)addContextDisplayToWindow:(NSNotification *)notification;
+ (DCMessageContextDisplayPlugin *)sharedInstance;
- (NSArray *)lastElements:(NSInteger)count inLogAtPath:(NSString *)path alsoStatus:(BOOL)alsoStatus;
- (NSArray *)elementsInLogFragment:(NSString *)text alsoStatus:(BOOL)alsoStatus;
- (id)contentForLogElement:(NSXMLElement *)element inChat:(AIChat *)chat serviceName:(NSString *)serviceName
				 accountID:(NSString *)accountID decoder:(AIHTMLDecoder *)decoder;
@end

@implementation DCMessageContextDisplayPlugin

+ (DCMessageContextDisplayPlugin *)sharedInstance
{
	return sharedInstance;
}

/**
 * @brief Install
 */
- (void)installPlugin
{
	isObserving = NO;
	
	//Setup our preferences
    [adium.preferenceController registerDefaults:[NSDictionary dictionaryNamed:CONTEXT_DISPLAY_DEFAULTS
																	  forClass:[self class]] 
										forGroup:PREF_GROUP_CONTEXT_DISPLAY];
	
	//Observe preference changes for whether or not to display message history
	[adium.preferenceController registerPreferenceObserver:self forGroup:PREF_GROUP_CONTEXT_DISPLAY];
	[adium.preferenceController registerPreferenceObserver:self forGroup:PREF_GROUP_LOGGING];
	
	sharedInstance = self;
	formatter = [[ISO8601DateFormatter alloc] init];
}

/**
 * @brief Uninstall
 */
- (void)uninstallPlugin
{
	[formatter release];
	[adium.preferenceController unregisterPreferenceObserver:self];
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)preferencesChangedForGroup:(NSString *)group key:(NSString *)key
								object:(AIListObject *)object preferenceDict:(NSDictionary *)prefDict firstTime:(BOOL)firstTime
{
	if (!object) {
		if ([group isEqualToString:PREF_GROUP_LOGGING]) {
			shouldDisplay = [[prefDict objectForKey:KEY_LOGGER_ENABLE] boolValue]
				&& [[adium.preferenceController preferenceForKey:KEY_DISPLAY_CONTEXT
														   group:PREF_GROUP_CONTEXT_DISPLAY] boolValue];
		} else if ([group isEqualToString:PREF_GROUP_CONTEXT_DISPLAY]) {
			shouldDisplay = [[prefDict objectForKey:KEY_DISPLAY_CONTEXT] boolValue]
				&& [[adium.preferenceController preferenceForKey:KEY_LOGGER_ENABLE
														  group:PREF_GROUP_LOGGING] boolValue];
			linesToDisplay = [[prefDict objectForKey:KEY_DISPLAY_LINES] integerValue];
		}
		
		if (shouldDisplay && linesToDisplay > 0 && !isObserving) {
			//Observe new message windows only if we aren't already observing them
			isObserving = YES;
			[[NSNotificationCenter defaultCenter] addObserver:self
													 selector:@selector(addContextDisplayToWindow:)
														 name:Chat_DidOpen 
													   object:nil];
			
		} else if (isObserving && (!shouldDisplay || linesToDisplay <= 0)) {
			//Remove observer
			isObserving = NO;
			[[NSNotificationCenter defaultCenter] removeObserver:self name:Chat_DidOpen object:nil];
			
		}
	}
}

/**
 * @brief Retrieve and display in-window message history
 *
 * Called in response to the Chat_DidOpen notification
 */
- (void)addContextDisplayToWindow:(NSNotification *)notification
{
	AIChat	*chat = (AIChat *)[notification object];
	
	NSArray	*context = [self contextForChat:chat];

	if (context && [context count] > 0 && shouldDisplay) {
		AIContentContext	*contextMessage;

		for(contextMessage in context) {
			/* Don't display immediately, so the message view can aggregate multiple message history items.
			 * As required, we post Content_ChatDidFinishAddingUntrackedContent when finished adding. */
			[contextMessage setDisplayContentImmediately:NO];
		
			[adium.contentController displayContentObject:contextMessage
										usingContentFilters:YES
												immediately:YES];
		}

		//We finished adding untracked content
		[[NSNotificationCenter defaultCenter] postNotificationName:Content_ChatDidFinishAddingUntrackedContent
												  object:chat];
	}
}
/*!
 * @brief Retrieve the message history for a particular chat
 *
 * Asks AILoggerPlugin for the path to the right file, and then reads that file from its end.
 */
- (NSArray *)contextForChat:(AIChat *)chat
{
	NSInteger linesLeftToFind = 0;

	if ([chat boolValueForProperty:@"Restored Chat"] && linesToDisplay < RESTORED_CHAT_CONTEXT_LINE_NUMBER) {
		linesLeftToFind = MAX(linesLeftToFind, RESTORED_CHAT_CONTEXT_LINE_NUMBER);
	} else {
		linesLeftToFind = linesToDisplay;		
	}
	
	return [self contextForChat:chat lines:linesLeftToFind alsoStatus:NO];
}

- (NSArray *)contextForChat:(AIChat *)chat lines:(NSInteger)linesLeftToFind alsoStatus:(BOOL)alsoStatus
{
	//If there's no log there, there's no message history. Bail out.
	NSArray *logPaths = [AILoggerPlugin sortedArrayOfLogFilesForChat:chat];
	
	if(!logPaths || linesLeftToFind == 0) return nil;
	
	NSString *logObjectUID = chat.name;
	if (!logObjectUID) logObjectUID = chat.listObject.UID;
	logObjectUID = [logObjectUID safeFilenameString];
	
	AIHTMLDecoder *decoder = [AIHTMLDecoder decoder];
	
	NSString *baseLogPath = [[AILoggerPlugin logBasePath] stringByAppendingPathComponent:
							 [AILoggerPlugin relativePathForLogWithObject:logObjectUID onAccount:chat.account]];	

	
	//Initialize a place to store found messages
	NSMutableArray *outerFoundContentContexts = [NSMutableArray arrayWithCapacity:linesLeftToFind]; 

	//Iterate over the elements of the log path array.
	NSEnumerator *pathsEnumerator = [logPaths objectEnumerator];
	NSString *logPath = nil;
	while (linesLeftToFind > 0 && (logPath = [pathsEnumerator nextObject])) {
		//If it's not a .chatlog, ignore it.
		if (![logPath hasSuffix:@".chatlog"])
			continue;
				
		//Stick the base path on to the beginning
		logPath = [baseLogPath stringByAppendingPathComponent:logPath];

		//By default, the xmlFilePath is the chat log file/bundle... if we find that the chatlog is a bundle, we'll use the xml file inside.
		NSString *xmlFilePath = logPath;

		BOOL isDir;
		if ([[NSFileManager defaultManager] fileExistsAtPath:logPath isDirectory:&isDir]) {
			/* If we have a chatLog bundle, we want to get the text content for the xml file inside */
			NSString *baseURL;
			if (isDir) {
				baseURL = logPath;
				xmlFilePath = [logPath stringByAppendingPathComponent:
							   [[[logPath lastPathComponent] stringByDeletingPathExtension] stringByAppendingPathExtension:@"xml"]];
			} else {
				baseURL = nil;
			}
			[decoder setBaseURL:baseURL];
		}

		//Service name and our own sender ID, to tell our messages from theirs
		NSString *serviceName = [[[[[logPath stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] lastPathComponent] componentsSeparatedByString:@"."] objectAtIndex:0U];
		NSString *accountID = [NSString stringWithFormat:@"%@.%@", chat.account.service.serviceID, chat.account.UID];

		NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
		NSArray *foundMessages = [self lastElements:linesLeftToFind
										 inLogAtPath:xmlFilePath
										  alsoStatus:alsoStatus];
		NSMutableArray *contentObjects = [NSMutableArray arrayWithCapacity:foundMessages.count];
		for (NSXMLElement *element in foundMessages) {
			id content = [self contentForLogElement:element
											 inChat:chat
										serviceName:serviceName
										  accountID:accountID
											decoder:decoder];
			if (content) [contentObjects addObject:content];
		}
		AILog(@"Context: %lu messages from %@", (unsigned long)contentObjects.count, [xmlFilePath lastPathComponent]);
		[outerFoundContentContexts replaceObjectsInRange:NSMakeRange(0, 0) withObjectsFromArray:contentObjects];
		linesLeftToFind -= contentObjects.count;
		[pool release];
	}

	if (linesLeftToFind > 0) {
		AILogWithSignature(@"Unable to find %lu logs for %@; we needed %lu more", (unsigned long)linesToDisplay, chat, (unsigned long)linesLeftToFind);
	}
	
	return outerFoundContentContexts;
}

#pragma mark Reading the end of a transcript

/*!
 * @brief The last <message> (and, if asked, <status>) elements of a chatlog file, oldest first.
 *
 * Reads the file from its end in growing chunks. Every element starts with
 * "<message " or "<status ", text that cannot occur inside an element because
 * message content is escaped XHTML, so a chunk cut at the first such tag is a
 * well-formed run of whole elements once wrapped in a root element.
 */
- (NSArray *)lastElements:(NSInteger)count inLogAtPath:(NSString *)path alsoStatus:(BOOL)alsoStatus
{
	NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
	if (!file || count <= 0) return [NSArray array];

	unsigned long long fileLength = [file seekToEndOfFile];
	unsigned long long chunkLength = 64 * 1024;
	NSArray *result = [NSArray array];

	while (YES) {
		unsigned long long start = (fileLength > chunkLength) ? fileLength - chunkLength : 0;
		[file seekToFileOffset:start];
		NSData *data = [file readDataOfLength:(NSUInteger)(fileLength - start)];
		NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
		if (!text) {
			// The chunk began inside a multi-byte character; drop the partial bytes.
			NSUInteger skip = 0;
			const unsigned char *bytes = data.bytes;
			while (skip < data.length && skip < 4 && (bytes[skip] & 0xC0) == 0x80) skip++;
			text = [[[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(skip, data.length - skip)]
										 encoding:NSUTF8StringEncoding] autorelease];
		}

		NSArray *elements = text ? [self elementsInLogFragment:text alsoStatus:alsoStatus] : nil;
		if (elements) result = elements;
		if ((NSInteger)result.count >= count || start == 0) break;
		chunkLength *= 4;
	}
	[file closeFile];

	if ((NSInteger)result.count > count) {
		result = [result subarrayWithRange:NSMakeRange(result.count - count, count)];
	}
	return result;
}

- (NSArray *)elementsInLogFragment:(NSString *)text alsoStatus:(BOOL)alsoStatus
{
	NSRange messageStart = [text rangeOfString:@"<message "];
	NSRange statusStart = [text rangeOfString:@"<status "];
	NSUInteger begin = MIN(messageStart.location, statusStart.location);
	if (begin == NSNotFound) return [NSArray array];

	// A log still being written has no closing </chat>; one that is closed has it after the last element.
	NSUInteger end = text.length;
	NSRange closing = [text rangeOfString:@"</chat>" options:NSBackwardsSearch];
	if (closing.location != NSNotFound && closing.location > begin) end = closing.location;

	NSString *fragment = [NSString stringWithFormat:@"<fragment>%@</fragment>",
						  [text substringWithRange:NSMakeRange(begin, end - begin)]];
	NSError *error = nil;
	NSXMLDocument *document = [[[NSXMLDocument alloc] initWithXMLString:fragment options:0 error:&error] autorelease];
	if (!document) {
		AILogWithSignature(@"Could not read transcript fragment: %@", error);
		return nil;
	}

	NSMutableArray *elements = [NSMutableArray array];
	for (NSXMLNode *node in [[document rootElement] children]) {
		if (node.kind != NSXMLElementKind) continue;
		if ([node.name isEqualToString:@"message"] || (alsoStatus && [node.name isEqualToString:@"status"])) {
			[elements addObject:node];
		}
	}
	return elements;
}

- (id)contentForLogElement:(NSXMLElement *)element
					inChat:(AIChat *)chat
			   serviceName:(NSString *)serviceName
				 accountID:(NSString *)accountID
				   decoder:(AIHTMLDecoder *)decoder
{
	NSString *timeString = [[element attributeForName:@"time"] stringValue];
	if (!timeString) return nil;
	NSDate *timeVal = [formatter dateFromString:timeString];

	if ([element.name isEqualToString:@"status"]) {
		return [[[AIContentStatus alloc] initWithChat:chat source:nil destination:nil date:timeVal] autorelease];
	}

	NSString *senderUID = [[element attributeForName:@"sender"] stringValue];
	NSString *autoreplyAttribute = [[element attributeForName:@"auto"] stringValue];
	NSString *sender = [NSString stringWithFormat:@"%@.%@", serviceName, senderUID];
	BOOL sentByMe = [sender isEqualToString:accountID];
	AIListObject *account = chat.account;

	NSMutableString *contents = [NSMutableString string];
	for (NSXMLNode *child in element.children) {
		[contents appendString:[child XMLString]];
	}

	/* Messages from the last five minutes continue the conversation instead of
	 * opening it, so they are not faded as context. */
	Class messageClass = (-[timeVal timeIntervalSinceNow] > 300.0) ? [AIContentContext class] : [AIContentMessage class];

	AIListContact *listContact = chat.isGroupChat ? [chat.account contactWithUID:senderUID] : chat.listObject;

	AIContentMessage *message = [messageClass messageInChat:chat
												 withSource:(sentByMe ? account : listContact)
												destination:(sentByMe ? (chat.isGroupChat ? nil : chat.listObject) : account)
													   date:timeVal
													message:[decoder decodeHTML:contents]
												  autoreply:(autoreplyAttribute && [autoreplyAttribute caseInsensitiveCompare:@"true"] == NSOrderedSame)];
	//Don't log this object
	[message setPostProcessContent:NO];
	[message setTrackContent:NO];
	return message;
}

@end
