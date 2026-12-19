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

#import "AIWebKitMessageViewController.h"
#import "AIWebkitMessageViewStyle.h"
#import "AIWebKitMessageViewPlugin.h"
#import "ESWebKitMessageViewPreferences.h"
#import "FDMessageViewResources.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <Adium/AIContactControllerProtocol.h>
#import <Adium/AIContentControllerProtocol.h>
#import <Adium/AIMenuControllerProtocol.h>
#import <Adium/AIAccount.h>
#import <Adium/AIChat.h>
#import <Adium/AIContentTopic.h>
#import <Adium/AIContentContext.h>
#import <Adium/AIContentObject.h>
#import <Adium/AIContentEvent.h>
#import <Adium/AIEmoticon.h>
#import <Adium/AIListContact.h>
#import <Adium/AIMetaContact.h>
#import <Adium/AIListObject.h>
#import <Adium/AIService.h>
#import <Adium/ESTextAndButtonsWindowController.h>
#import <Adium/AIHTMLDecoder.h>
#import <AIUtilities/AIArrayAdditions.h>
#import <AIUtilities/AIColorAdditions.h>
#import <AIUtilities/AIDateFormatterAdditions.h>
#import <AIUtilities/AIFileManagerAdditions.h>
#import <AIUtilities/AIImageAdditions.h>
#import <AIUtilities/AIMenuAdditions.h>
#import <AIUtilities/AIMutableStringAdditions.h>
#import <AIUtilities/AIPasteboardAdditions.h>
#import <AIUtilities/AIStringAdditions.h>
#import <AIUtilities/AIAttributedStringAdditions.h>

#define KEY_WEBKIT_CHATS_USING_CACHED_ICON @"WebKit:Chats Using Cached Icon"

#define USE_FASTER_BUT_BUGGY_WEBKIT_PREFERENCE_CHANGE_HANDLING FALSE

#define TEMPORARY_FILE_PREFIX	@"TEMP"

@interface AIWebKitMessageViewController ()
- (id)initForChat:(AIChat *)inChat withPlugin:(AIWebKitMessageViewPlugin *)inPlugin;
- (void)_initWebView;
- (void)_primeWebViewAndReprocessContent:(BOOL)reprocessContent;
- (void)_updateWebViewForCurrentPreferences;
- (void)_updateVariantWithoutPrimingView;
- (void)processQueuedContent;
- (void)_processContentObject:(AIContentObject *)content willAddMoreContentObjects:(BOOL)willAddMoreContentObjects;
- (void)_appendContent:(AIContentObject *)content similar:(BOOL)contentIsSimilar willAddMoreContentObjects:(BOOL)willAddMoreContentObjects replaceLastContent:(BOOL)replaceLastContent;
- (void)queueScript:(NSString *)script;
- (void)flushScripts;
- (void)webViewIsReady;

- (NSString *)_webKitBackgroundImagePathForUniqueID:(NSInteger)uniqueID;
- (NSString *)_webKitUserIconPathForObject:(AIListObject *)inObject;
- (void)releaseCurrentWebKitUserIconForObject:(AIListObject *)inObject;
- (void)releaseAllCachedIcons;
- (void)updateUserIconForObject:(AIListObject *)inObject;
- (void)userIconForObjectDidChange:(AIListObject *)inObject;
- (void)updateServiceIcon;
- (void)updateTopic;

- (void)participatingListObjectsChanged:(NSNotification *)notification;
- (void)sourceOrDestinationChanged:(NSNotification *)notification;
- (BOOL)shouldHandleDragWithPasteboard:(NSPasteboard *)pasteboard;
- (void)enqueueContentObject:(AIContentObject *)contentObject;
- (void)processQueuedContent;
- (void) setIsGroupChat:(BOOL) flag;

- (void)contentObjectAdded:(NSNotification *)notification;
- (void)chatDidFinishAddingUntrackedContent:(NSNotification *)notification;
- (void)customEmoticonUpdated:(NSNotification *)inNotification;
- (void)listObjectAttributesChanged:(NSNotification *)notification;
@end

static NSArray *draggedTypes = nil;

/// Runs a statement for each node matching a selector, in the page and among messages still waiting to be
/// grouped (the template's coalescedHTML holds them for a moment before they join the page).
static NSString * const FDEveryMessageScript =
	@"var roots = [document]; if (window.coalescedHTML && coalescedHTML.fragment) roots.push(coalescedHTML.fragment);"
	@"roots.forEach(function (root) { root.querySelectorAll(%@).forEach(function (n) { %@ }); });";

@implementation AIWebKitMessageViewController

+ (AIWebKitMessageViewController *)messageDisplayControllerForChat:(AIChat *)inChat withPlugin:(AIWebKitMessageViewPlugin *)inPlugin
{
    return [[[self alloc] initForChat:inChat withPlugin:inPlugin] autorelease];
}

- (id)initForChat:(AIChat *)inChat withPlugin:(AIWebKitMessageViewPlugin *)inPlugin
{
    //init
    if ((self = [super init])) {
		[self _initWebView];
		
		chat = [inChat retain];
		plugin = [inPlugin retain];
		contentQueue = [[NSMutableArray alloc] init];
		objectIconPathDict = [[NSMutableDictionary alloc] init];
		objectsWithUserIconsArray = [[NSMutableArray alloc] init];
		shouldReflectPreferenceChanges = NO;
		storedContentObjects = [[NSMutableArray alloc] init];
		shownGroupSizes = [[NSMutableArray alloc] init];
		replayMarks = [[NSMutableArray alloc] init];
		/* If we receive content before gaining focus, we'll want to know the first content received is the first to be
		 * classed as such.
		 */
		nextMessageFocus = YES;
		nextMessageRegainedFocus = YES;
		
		//Observe preference changes.
		[adium.preferenceController registerPreferenceObserver:self forGroup:PREF_GROUP_WEBKIT_REGULAR_MESSAGE_DISPLAY];
		[adium.preferenceController registerPreferenceObserver:self forGroup:PREF_GROUP_WEBKIT_GROUP_MESSAGE_DISPLAY];
		[adium.preferenceController registerPreferenceObserver:self forGroup:PREF_GROUP_WEBKIT_BACKGROUND_IMAGES];
		
		//Set ourselves up initially.
		[self _updateWebViewForCurrentPreferences];
		
		//Observe participants list changes
		[[NSNotificationCenter defaultCenter] addObserver:self 
									   selector:@selector(participatingListObjectsChanged:)
										   name:Chat_ParticipatingListObjectsChanged 
										 object:inChat];

		//Observe source/destination changes
		[[NSNotificationCenter defaultCenter] addObserver:self 
									   selector:@selector(sourceOrDestinationChanged:)
										   name:Chat_SourceChanged 
										 object:inChat];
		[[NSNotificationCenter defaultCenter] addObserver:self 
									   selector:@selector(sourceOrDestinationChanged:)
										   name:Chat_DestinationChanged 
										 object:inChat];
		
		//Observe content additons
		[[NSNotificationCenter defaultCenter] addObserver:self 
									   selector:@selector(contentObjectAdded:)
										   name:Content_ContentObjectAdded 
										 object:inChat];
		[[NSNotificationCenter defaultCenter] addObserver:self 
									   selector:@selector(chatDidFinishAddingUntrackedContent:)
										   name:Content_ChatDidFinishAddingUntrackedContent 
										 object:inChat];

		[[NSNotificationCenter defaultCenter] addObserver:self
									   selector:@selector(customEmoticonUpdated:)
										   name:@"AICustomEmoticonUpdated"
										 object:inChat];
	}
	
    return self;
}

- (void)messageViewIsClosing
{
	[webView stopLoading];
	webView.messageDelegate = nil;

	//Release the web view
	[webView release]; webView = nil;
}

/*!
 * @brief Deallocate
 */
- (void)dealloc
{
	[self releaseAllCachedIcons];

	[plugin release]; plugin = nil;
	[objectsWithUserIconsArray release]; objectsWithUserIconsArray = nil;
	[objectIconPathDict release]; objectIconPathDict = nil;

	//Stop any delayed requests and remove all observers
	[NSObject cancelPreviousPerformRequestsWithTarget:self];
	[adium.preferenceController unregisterPreferenceObserver:self];
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	
	//Clean up style/variant info
	[messageStyle release]; messageStyle = nil;
	[activeStyle release]; activeStyle = nil;
	[preferenceGroup release]; preferenceGroup = nil;
	
	//Cleanup content processing
	[contentQueue release]; contentQueue = nil;
	[storedContentObjects release]; storedContentObjects = nil;
	[shownGroupSizes release]; shownGroupSizes = nil;
	[replayMarks release]; replayMarks = nil;
	[lastFocusContent release]; lastFocusContent = nil;
	[previousContent release]; previousContent = nil;

	//Release the chat
	[chat release]; chat = nil;

	[pendingScript release]; pendingScript = nil;
	webView.messageDelegate = nil;
	[webView release]; webView = nil;

	[super dealloc];
}

- (void)setShouldReflectPreferenceChanges:(BOOL)inValue
{
	shouldReflectPreferenceChanges = inValue;
}

- (void)adiumPrint:(id)sender
{
	NSPrintOperation *operation = [webView printOperationWithPrintInfo:[NSPrintInfo sharedPrintInfo]];
	// WebKit lays the pages out for the view's frame; a print view with no frame prints blank pages.
	operation.view.frame = webView.bounds;
	[operation runOperationModalForWindow:[webView window] delegate:nil didRunSelector:NULL contextInfo:NULL];
}

//WebView --------------------------------------------------------------------------------------------------
#pragma mark WebView

@synthesize messageStyle, messageView = webView;

- (NSView *)messageScrollView
{
	// The web view scrolls itself; keys pressed in the entry field come here to move through the transcript.
	return webView;
}

/*!
 * @brief Apply preference changes to our webview
 */
- (void)preferencesChangedForGroup:(NSString *)group key:(NSString *)key object:(AIListObject *)object
					preferenceDict:(NSDictionary *)prefDict firstTime:(BOOL)firstTime
{
	// First time won't occur because preferenceGroup is not yet set. Don't run on the assumption that it is, end early.
	if (!preferenceGroup)
		return;
	
	if ([group isEqualToString:preferenceGroup]) {
#if USE_FASTER_BUT_BUGGY_WEBKIT_PREFERENCE_CHANGE_HANDLING
		NSString		*variantKey = [plugin styleSpecificKey:@"Variant" forStyle:activeStyle];
		//Variant changes we can apply immediately.  All other changes require us to reload the view
		if (!firstTime && [key isEqualToString:variantKey]) {
			messageStyle.activeVariant = [prefDict objectForKey:variantKey];
			[self _updateVariantWithoutPrimingView];
			
		} else if (shouldReflectPreferenceChanges) {
			//Ignore changes related to our background image cache.  These keys are used for storage only and aren't
			//something we need to update in response to.  All other display changes we update our view for.
			if (![key isEqualToString:@"BackgroundCacheUniqueID"] &&
			    ![key isEqualToString:[plugin styleSpecificKey:@"BackgroundCachePath" forStyle:activeStyle]] &&
				![key isEqualToString:KEY_CURRENT_WEBKIT_STYLE_PATH]) {
				[self _updateWebViewForCurrentPreferences];
			}
		}
#else
		if (shouldReflectPreferenceChanges) {
			//Ignore changes related to our background image cache.  These keys are used for storage only and aren't
			//something we need to update in response to.  All other display changes we update our view for.
			if (![key isEqualToString:@"BackgroundCacheUniqueID"] &&
			    ![key isEqualToString:[plugin styleSpecificKey:@"BackgroundCachePath" forStyle:activeStyle]] &&
				(![key isEqualToString:KEY_CURRENT_WEBKIT_STYLE_PATH] || shouldReflectPreferenceChanges)) {
				if (!isUpdatingWebViewForCurrentPreferences) {
					[self _updateWebViewForCurrentPreferences];
				}
			}
		}
#endif
	}
	
	if (([group isEqualToString:PREF_GROUP_WEBKIT_BACKGROUND_IMAGES] && shouldReflectPreferenceChanges)) {
		//If the background image changes, wipe the cache and update for the new image
		[adium.preferenceController setPreference:nil
											 forKey:[plugin styleSpecificKey:@"BackgroundCachePath" forStyle:activeStyle]
											  group:preferenceGroup];	
		if (!isUpdatingWebViewForCurrentPreferences) {
			[self _updateWebViewForCurrentPreferences];
		}
	}	
}

/*!
 * @brief Initialiaze the web view
 */
- (void)_initWebView
{
	//Create our webview
	webView = [[FDMessageWebView alloc] initWithFrame:NSMakeRect(0,0,100,100)]; //Arbitrary frame
	[webView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
	webView.messageDelegate = self;

	if (!draggedTypes) {
		draggedTypes = [[NSArray alloc] initWithObjects:
			NSFilenamesPboardType,
			AIiTunesTrackPboardType,
			NSTIFFPboardType,
			NSPDFPboardType,
			NSHTMLPboardType,
			NSFileContentsPboardType,
			NSRTFPboardType,
			NSStringPboardType,
			NSPostScriptPboardType,
			nil];
	}
	[webView registerForDraggedTypes:draggedTypes];
}

/*!
 * @brief Updates our webview to the current preferences, priming the view
 */
- (void)_updateWebViewForCurrentPreferences
{
	static dispatch_queue_t webViewUpdateQueue = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		webViewUpdateQueue = dispatch_queue_create("im.adium.AIWebKitMessageViewController.webViewUpdateQueue", 0);
	});
	
	isUpdatingWebViewForCurrentPreferences = YES;
	dispatch_sync(webViewUpdateQueue, ^{
		NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
		//Cleanup first
		[messageStyle autorelease]; messageStyle = nil;
		[activeStyle release]; activeStyle = nil;
		
		//Load the message style
		messageStyle = [[plugin currentMessageStyleForChat:chat] retain];
		activeStyle = [[[messageStyle bundle] bundleIdentifier] retain];
		preferenceGroup = [[plugin preferenceGroupForChat:chat] retain];
		
		//Get the prefered variant (or the default if a prefered is not available)
		NSString *activeVariant;
		activeVariant = [adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"Variant" forStyle:activeStyle]
															   group:preferenceGroup];
		if (!activeVariant || ![[messageStyle availableVariants] containsObject:activeVariant])
			activeVariant = [messageStyle defaultVariant];
		if (!activeVariant || ![[messageStyle availableVariants] containsObject:activeVariant]) {
			/* If the message style doesn't specify a default variant, choose the first one.
			 * Note: Old styles (styleVersion < 3) will always report a variant for defaultVariant.
			 */
			NSArray *availableVariants = [messageStyle availableVariants];
			if ([availableVariants count]) {
				activeVariant = [availableVariants objectAtIndex:0];
			}
		}
		messageStyle.activeVariant = activeVariant;
		
		NSDictionary *prefDict = [adium.preferenceController preferencesForGroup:preferenceGroup];
		
		//Update message style behavior: XXX move this somewhere not per-chat
		[messageStyle setShowUserIcons:[[prefDict objectForKey:KEY_WEBKIT_SHOW_USER_ICONS] boolValue]];
		[messageStyle setShowHeader:[[prefDict objectForKey:KEY_WEBKIT_SHOW_HEADER] boolValue]];
		[messageStyle setUseCustomNameFormat:[[prefDict objectForKey:KEY_WEBKIT_USE_NAME_FORMAT] boolValue]];
		[messageStyle setNameFormat:[[prefDict objectForKey:KEY_WEBKIT_NAME_FORMAT] intValue]];
		[messageStyle setDateFormat:[prefDict objectForKey:KEY_WEBKIT_TIME_STAMP_FORMAT]];
		[messageStyle setShowIncomingMessageColors:[[prefDict objectForKey:KEY_WEBKIT_SHOW_MESSAGE_COLORS] boolValue]];
		[messageStyle setShowIncomingMessageFonts:[[prefDict objectForKey:KEY_WEBKIT_SHOW_MESSAGE_FONTS] boolValue]];
		
		//Custom background image
		//Webkit wants to load these from disk, but we have it stuffed in a plist.  So we'll write it out as an image
		//into the cache and have webkit fetch from there.
		NSString	*cachePath = nil;
		if ([[adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"UseCustomBackground" forStyle:activeStyle]
													group:preferenceGroup] boolValue]) {
			cachePath = [adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"BackgroundCachePath" forStyle:activeStyle]
															   group:preferenceGroup];
			if (!cachePath || ![[NSFileManager defaultManager] fileExistsAtPath:cachePath]) {
				NSData	*backgroundImage = [adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"Background" forStyle:activeStyle]
																				 group:PREF_GROUP_WEBKIT_BACKGROUND_IMAGES];
				
				if (backgroundImage) {
					//Generate a unique cache ID for this image
					NSInteger	uniqueID = [[adium.preferenceController preferenceForKey:@"BackgroundCacheUniqueID"
																				 group:preferenceGroup] integerValue] + 1;
					[adium.preferenceController setPreference:[NSNumber numberWithInteger:uniqueID]
													   forKey:@"BackgroundCacheUniqueID"
														group:preferenceGroup];
					
					//Cache the image under that unique ID
					//Since we prefix the filename with TEMP, Adium will automatically clean it up on quit
					cachePath = [self _webKitBackgroundImagePathForUniqueID:uniqueID];
					[backgroundImage writeToFile:cachePath atomically:YES];
					
					//Remember where we cached it
					[adium.preferenceController setPreference:cachePath
													   forKey:[plugin styleSpecificKey:@"BackgroundCachePath" forStyle:activeStyle]
														group:preferenceGroup];
				} else {
					cachePath = @""; //No custom image found
				}
			}
			
			[messageStyle setCustomBackgroundColor:[[adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"BackgroundColor" forStyle:activeStyle]
																						   group:preferenceGroup] representedColor]];
		} else {
			[messageStyle setCustomBackgroundColor:nil];
		}
		
		[messageStyle setCustomBackgroundPath:cachePath];
		[messageStyle setCustomBackgroundType:[[adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"BackgroundType" forStyle:activeStyle]
																					  group:preferenceGroup] intValue]];
		
		BOOL isBackgroundTransparent = [[self messageStyle] isBackgroundTransparent];
		webView.transparent = isBackgroundTransparent;
		NSWindow *win = [webView window];
		if(win)
			[win setOpaque:!isBackgroundTransparent];
		
		//Update webview font settings
		NSString	*fontFamily = [adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"FontFamily" forStyle:activeStyle]
																	  group:preferenceGroup];
		[webView setFontFamily:(fontFamily ? fontFamily : [messageStyle defaultFontFamily])];
		
		NSNumber	*fontSize = [adium.preferenceController preferenceForKey:[plugin styleSpecificKey:@"FontSize" forStyle:activeStyle]
																	group:preferenceGroup];
		[webView setDefaultFontSize:[(fontSize ? fontSize : [messageStyle defaultFontSize]) intValue]];
		
		NSNumber	*minSize = [adium.preferenceController preferenceForKey:KEY_WEBKIT_MIN_FONT_SIZE
																   group:preferenceGroup];
		webView.configuration.preferences.minimumFontSize = (minSize ? [minSize intValue] : 1);
		
		//Update our icons before doing any loading
		[self sourceOrDestinationChanged:nil];
		
		//Prime the webview with the new style/variant and settings, and re-insert all our content back into the view
		[self _primeWebViewAndReprocessContent:YES];
		[pool release];
		isUpdatingWebViewForCurrentPreferences = NO;
	});
}

/*!
 * @brief Updates our webview to the currently active varient without refreshing the view
 */
- (void)_updateVariantWithoutPrimingView
{
	//We can only change the variant if the web view is ready.  If it's not ready we wait a bit and try again.
	if (webViewIsReady) {
		[self queueScript:[messageStyle scriptForChangingVariant]];
	} else {
		[self performSelector:@selector(_updateVariantWithoutPrimingView) withObject:nil afterDelay:NEW_CONTENT_RETRY_DELAY];
	}
}

/*!
 *	@brief Clears the view from displayed messages
 *
 *	Implements the method defined in protocol AIMessageDisplayController
 */
- (void)clearView
{
	[self _primeWebViewAndReprocessContent:NO];
	[previousContent release];
	previousContent = nil;
	nextMessageFocus = NO;
	nextMessageRegainedFocus = NO;
	[chat clearUnviewedContentCount];
}

/*!
 * @brief Primes our webview to the currently active style and variant
 *
 * The webview won't be ready right away, so we flag it as not ready and set ourself as the frame load delegate so
 * it will let us know when it's good to go.  If reprocessContent is NO, all content in the view will be lost.
 */
- (void)_primeWebViewAndReprocessContent:(BOOL)reprocessContent
{
	webViewIsReady = NO;
	documentIsReady = NO;

	//Scripts written for the page being replaced have nothing to run against, and its marks are gone with it
	[pendingScript setString:@""];
	[webView removeAllMarks];

	//The new page starts with no groups; drawing the kept messages again makes the same ones
	[shownGroupSizes removeAllObjects];
	consecutiveContentCount = 0;
	[lastFocusContent release]; lastFocusContent = nil;

	//The page comes through the message view's own scheme, which serves it with a policy that blocks network loads
	[webView loadRequest:[NSURLRequest requestWithURL:[[FDMessageViewResources sharedResources] URLForPageWithHTML:[messageStyle baseTemplateForChat:chat]]]];

	//Keep the objects waiting to be added, to append them after the topic and the messages drawn again
	NSArray *currentContentQueue = [[contentQueue copy] autorelease];
	[contentQueue removeAllObjects];

	if(chat.isGroupChat && chat.supportsTopic) {
		// Force a topic update, so we set our topic appropriately. It goes first, as it did when the chat
		// opened: the header's height decides where every message, and every mark, lies.
		[self updateTopic];
	}
	
	if (reprocessContent) {
		//Add our stored content objects to the content queue; the topic before them is drawn again too
		[contentQueue addObjectsFromArray:storedContentObjects];
		replayRemaining = contentQueue.count;
		[storedContentObjects removeAllObjects];
		if (!replayRemaining) [self _finishReplay];

		//We're still holding onto the previousContent from before, which is no longer accurate. Release it.
		[previousContent release]; previousContent = nil;
	} else {
		[storedContentObjects removeAllObjects];
		[replayMarks removeAllObjects];
		replayRemaining = 0;
		readingPositionOwed = NO;
		scrollToReadingPositionAfterBatch = NO;
	}

	//Add the old content queue back in
	[contentQueue addObjectsFromArray:currentContentQueue];
}

/*!
 * @brief Add the marks, other than mentions, that went before the stored message at this index
 *
 * Mention marks come back with their messages; marks for where focus was lost and marks the user added
 * are kept by position, as the number of stored messages before them.
 */
- (void)_addReplayMarksAtIndex:(NSUInteger)index
{
	for (NSDictionary *mark in replayMarks) {
		if ([[mark objectForKey:@"index"] unsignedIntegerValue] != index) continue;
		[webView addMarkWithIdentifier:[mark objectForKey:@"identifier"] color:[mark objectForKey:@"color"]];
	}
}

- (void)_recordReplayMarkWithIdentifier:(NSString *)identifier color:(NSColor *)color
{
	NSMutableDictionary *mark = [NSMutableDictionary dictionaryWithObject:@(storedContentObjects.count) forKey:@"index"];
	if (identifier) [mark setObject:identifier forKey:@"identifier"];
	if (color) [mark setObject:color forKey:@"color"];
	[replayMarks addObject:mark];
}

/*!
 * @brief Every kept message is drawn again: put back the marks after the last one, and where the reader was
 */
- (void)_finishReplay
{
	[self _addReplayMarksAtIndex:storedContentObjects.count];
	if (readingPositionOwed) scrollToReadingPositionAfterBatch = YES;
}

/*!
 * @brief Keep the view to its scrollback limit, removing whole groups from the top
 *
 * Messages leave in batches of a tenth of the limit, so the page is not rewritten for every new message.
 */
- (void)_trimToScrollbackLimit
{
	NSUInteger limit = [[adium.preferenceController preferenceForKey:KEY_WEBKIT_SCROLLBACK_LIMIT
																group:PREF_GROUP_WEBKIT_REGULAR_MESSAGE_DISPLAY] unsignedIntegerValue];
	if (!limit || replayRemaining || storedContentObjects.count <= limit + limit / 10) return;

	NSUInteger dropMessages = 0, dropGroups = 0, lastGroup = shownGroupSizes.count - 1;
	while (dropGroups < lastGroup && storedContentObjects.count - dropMessages > limit)
		dropMessages += [[shownGroupSizes objectAtIndex:dropGroups++] unsignedIntegerValue];
	//A date line with no messages left before the next one goes too
	while (dropGroups < lastGroup && [[shownGroupSizes objectAtIndex:dropGroups] unsignedIntegerValue] == 0)
		dropGroups++;
	if (!dropGroups) return;

	[storedContentObjects removeObjectsInRange:NSMakeRange(0, dropMessages)];
	[shownGroupSizes removeObjectsInRange:NSMakeRange(0, dropGroups)];
	NSMutableArray *keptMarks = [NSMutableArray array];
	for (NSDictionary *mark in replayMarks) {
		NSUInteger index = [[mark objectForKey:@"index"] unsignedIntegerValue];
		if (index < dropMessages) continue;
		NSMutableDictionary *moved = [[mark mutableCopy] autorelease];
		[moved setObject:@(index - dropMessages) forKey:@"index"];
		[keptMarks addObject:moved];
	}
	[replayMarks setArray:keptMarks];
	if (lastFocusContent && ![storedContentObjects containsObject:lastFocusContent]) {
		[lastFocusContent release]; lastFocusContent = nil;
	}

	//Draw what is still waiting to be grouped, then remove everything before the first group kept. A reader
	//scrolled up keeps the same messages in view.
	[self queueScript:[NSString stringWithFormat:@"(function (groups) {"
		"if (window.coalescedHTML && coalescedHTML.cancel) coalescedHTML.cancel();"
		"var chat = document.getElementById('Chat'), seen = 0, end = null;"
		"for (var node = chat ? chat.firstChild : null; node; node = node.nextSibling)"
		"  if (node.nodeType === Node.COMMENT_NODE && node.data === '" FDMessageGroupMarker "' && ++seen > groups) { end = node; break; }"
		"if (!end) return;"
		"var root = document.scrollingElement || document.documentElement;"
		"var following = root.scrollHeight - (window.scrollY + window.innerHeight) <= 8;"
		//How far the first message kept moves up, which is not always how much shorter the page gets: the
		//first group in a page can have margins of its own.
		"var first = end.nextElementSibling;"
		"function top() { return first ? first.getBoundingClientRect().top + window.scrollY : 0; }"
		"var before = top();"
		"var range = document.createRange(); range.setStart(chat, 0); range.setEndBefore(end); range.deleteContents();"
		"var removed = before - top();"
		"if (removed > 0 && !following) window.scrollBy(0, -removed);"
		//The marks on the messages removed went with them; the others moved up
		"if (window.__fadimReport) __fadimReport();"
		"})(%lu);", (unsigned long)dropGroups]];
}

/*!
 * @brief Sets the class 'groupchat' on the #Chat element, to allow styles to modify their appearance based on whether we're in a groupchat
 *
 * If/when we support transforming chats to/from groupchats we'll need to observe that and call this as appropriate
 */
- (void) setIsGroupChat:(BOOL) flag
{
	[self queueScript:[NSString stringWithFormat:@"var c = document.getElementById('Chat'); if (c) c.classList.toggle('groupchat', %@);",
					   flag ? @"true" : @"false"]];
}

/*!
 * @brief Run a script in the page after the ones queued before it
 *
 * Scripts wait until the page is ready, and all scripts queued in one pass of the run loop go to the page together.
 */
- (void)queueScript:(NSString *)script
{
	if (![script length]) return;
	if (!pendingScript) pendingScript = [[NSMutableString alloc] init];
	//One failing script must not stop the ones after it, and its variables stay its own
	[pendingScript appendFormat:@"try { (function () {\n%@\n})(); } catch (e) {}\n", script];

	if (!scriptFlushScheduled) {
		scriptFlushScheduled = YES;
		dispatch_async(dispatch_get_main_queue(), ^{
			scriptFlushScheduled = NO;
			[self flushScripts];
		});
	}
}

- (void)flushScripts
{
	if (!webViewIsReady || !documentIsReady || ![pendingScript length]) return;
	NSString *script = [[pendingScript copy] autorelease];
	[pendingScript setString:@""];
	[webView runScript:script];
}

//Content --------------------------------------------------------------------------------------------------------------
#pragma mark Content
/*!
 * @brief Append new content to our processing queue
 */
- (void)contentObjectAdded:(NSNotification *)notification
{
	AIContentObject	*contentObject = [[notification userInfo] objectForKey:@"AIContentObject"];
	[self enqueueContentObject:contentObject];
}

- (void)enqueueContentObject:(AIContentObject *)contentObject
{
	[contentQueue addObject:contentObject];
	
	/* Immediately update our display if the content requires it.
	* This is NO, for example, when we receive an entire block of message history content so that we can avoid scrolling
	* after each one.
	*/
	if ([contentObject displayContentImmediately]) {
		[self processQueuedContent];
	}
}

/*!
 * @brief Our chat finished adding untracked content
 */
- (void)chatDidFinishAddingUntrackedContent:(NSNotification *)notification
{
	[self processQueuedContent];	
}

/*!
 * @brief Append new content to our processing queueProcess any content in the queuee
 */
- (void)processQueuedContent
{
	dispatch_async(dispatch_get_main_queue(), ^{
		NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
		/* If the webview isn't ready, assume we have at least one piece of content left to display */
		NSUInteger	contentQueueCount = 1;
		NSUInteger	objectsAdded = 0;
		
		if (webViewIsReady && documentIsReady) {
			contentQueueCount = contentQueue.count;
			
			while (contentQueueCount > 0) {
				BOOL willAddMoreContent = (contentQueueCount > 1);
				
				//Display the content
				AIContentObject *content = [contentQueue objectAtIndex:0];
				BOOL isTopic = [content.type isEqualToString:CONTENT_TOPIC_TYPE];
				if (replayRemaining && !isTopic) [self _addReplayMarksAtIndex:storedContentObjects.count];
				[self _processContentObject:content 
				  willAddMoreContentObjects:willAddMoreContent];
				
				//Keep what the page shows, to draw it again in a new page. A new page always shows the current topic.
				if (!isTopic) {
					[storedContentObjects addObject:content];
				}
				
				//Remove the content we just displayed from the queue
				[contentQueue removeObjectAtIndex:0];
				objectsAdded++;
				contentQueueCount--;
				if (replayRemaining && --replayRemaining == 0) [self _finishReplay];
			}
			if (objectsAdded) [self _trimToScrollbackLimit];
		}
		
		/* If we added two or more objects, we may want to scroll to the bottom now, having not done it as each object
		 * was added.
		 */
		if (objectsAdded > 1) {
			NSString	*scrollToBottomScript = [messageStyle scriptForScrollingAfterAddingMultipleContentObjects];
			
			if (scrollToBottomScript) {
				[self queueScript:scrollToBottomScript];
			}
		}

		//A page drawn again goes back to where the reader was, after the scroll to the bottom a new page gets.
		//What is still waiting to be grouped is drawn first, so the page is as long as it will be. A reader
		//who was not at the bottom stops the page following new messages, whatever a style's own scrolling
		//to the bottom left the template thinking. Either way the page then says it is back, in a report
		//of where it now is; until that arrives the place is still owed, even if the page ends again.
		if (scrollToReadingPositionAfterBatch) {
			scrollToReadingPositionAfterBatch = NO;
			if (readingAtBottom) {
				[self queueScript:@"window.__fadimReport && __fadimReport(true);"];
			} else {
				[self queueScript:[NSString stringWithFormat:@"if (window.coalescedHTML && coalescedHTML.cancel) coalescedHTML.cancel();"
								   @"window.scrollTo(0, %f);"
								   @"if (typeof followingBottom !== 'undefined') { followingBottom = false; lastScrollY = window.scrollY; }"
								   @"window.__fadimReport && __fadimReport(true);", readingPosition]];
			}
		}

		if (objectsAdded) {
			//Tell the marks how long the page now is
			[self queueScript:@"window.__fadimReport && __fadimReport();"];
			[self flushScripts];
			NSAccessibilityPostNotification(webView, NSAccessibilityValueChangedNotification);
		}
		
		//If there is still content to process (the webview wasn't ready), we'll try again after a brief delay
		if (contentQueueCount) {
			double delayInSeconds = NEW_CONTENT_RETRY_DELAY;
			dispatch_time_t popTime = dispatch_time(DISPATCH_TIME_NOW, delayInSeconds * NSEC_PER_SEC);
			dispatch_after(popTime, dispatch_get_main_queue(), ^(void){
				[self processQueuedContent];
			});
		}
		[pool release];
	});
}

/*!
 * @brief Process and then append a content object
 */
- (void)_processContentObject:(AIContentObject *)content willAddMoreContentObjects:(BOOL)willAddMoreContentObjects
{
	AIContentEvent	*dateSeparator = nil;
	BOOL			replaceLastContent = NO;

	/*
	 If the day has changed since our last message (or if there was no previous message and 
	 we are about to display context), insert a date line.
	 */
	if ((!previousContent && [content isKindOfClass:[AIContentContext class]]) ||
	   (![content isFromSameDayAsContent:previousContent])) {
		
		__block NSString *dateMessage;
		[NSDateFormatter withLocalizedDateFormatterPerform:^(NSDateFormatter *dateFormatter){
			dateMessage = [[dateFormatter stringFromDate:content.date] retain];
		}];
		[dateMessage autorelease];
		
		dateSeparator = [AIContentEvent statusInChat:content.chat
										  withSource:content.chat.listObject
										 destination:content.chat.account
												date:content.date
											 message:[[[NSAttributedString alloc] initWithString:dateMessage
																					  attributes:[adium.contentController defaultFormattingAttributes]] autorelease]
											withType:@"date_separator"];

		if ([content isKindOfClass:[AIContentContext class]])
			[dateSeparator addDisplayClass:@"history"];

		//Add the date header
		[self _appendContent:dateSeparator 
					 similar:NO
			willAddMoreContentObjects:YES
		  replaceLastContent:NO];
		[previousContent release]; previousContent = [dateSeparator retain];
	}
	
	BOOL similar = (previousContent && [content isSimilarToContent:previousContent]);
	if ([previousContent isKindOfClass:[AIContentStatus class]] && [content isKindOfClass:[AIContentStatus class]] &&
		[[(AIContentStatus *)previousContent coalescingKey] isEqualToString:[(AIContentStatus *)content coalescingKey]]) {
		similar = NO;
		replaceLastContent = YES;
	}

	/* Each consecutive message nests inside the one before it, and WebKit stops drawing elements nested
	 * about 500 deep: a long run from one sender (a bot, a paste, a replay) would go blank. Start a new
	 * group, with the sender shown again, every MAX_CONSECUTIVE_MESSAGES messages.
	 */
	if (similar && ++consecutiveContentCount >= MAX_CONSECUTIVE_MESSAGES) similar = NO;
	if (!similar) consecutiveContentCount = 0;

	if ([content.type isEqualToString:CONTENT_TOPIC_TYPE]) {
		if (((AIContentTopic *)content).actuallyBlank) {
			content.message = [NSAttributedString stringWithString:@""];
		}
		
		[self queueScript:[NSString stringWithFormat:@"var t = document.getElementById('topic'); if (t) { t.title = %@; t.innerHTML = %@; }",
						   FDJavaScriptString(content.message.string),
						   FDJavaScriptString([messageStyle completedTemplateForContent:content similar:similar])]];
	} else {
		// Mark the current location (the start of this element) if it's a mention.
		if (content.trackContent && [content.displayClasses containsObject:@"mention"]) {
			[webView addMarkWithIdentifier:nil color:nil];
		}
		
		// A message drawn again keeps the focus classes it was given and its marks come back by position;
		// whether the chat has focus now says nothing about it.
		if (!replayRemaining && content.postProcessContent && adium.interfaceController.activeChat != content.chat) {
			if (nextMessageFocus) {
				[webView addMarkWithIdentifier:@"focus" color:[NSColor redColor]];
				[self _recordReplayMarkWithIdentifier:@"focus" color:[NSColor redColor]];
				
				// Add a class for "first content to lose focus" if this is a group chat
				if (content.chat.isGroupChat)
					[content addDisplayClass:@"firstFocus"];
				
				nextMessageFocus = NO;
				nextMessageRegainedFocus = YES;
			}

			// Add a class for "this content received while out of focus"
			if (content.chat.isGroupChat) {
				[content addDisplayClass:@"focus"];
				[content addDisplayClass:@"lastFocus"];
				
				// if there's something else already lastFocus, then unset it
				[self queueScript:[NSString stringWithFormat:FDEveryMessageScript, @"'.lastFocus'", @"n.classList.remove('lastFocus');"]];
				[lastFocusContent removeDisplayClass:@"lastFocus"];
				[lastFocusContent release]; lastFocusContent = [content retain];
			}
		}
		
		/* Only if the message is a group chat message that should be postprocessed, and it's in the active chat
		 * with something already focussed (!nextMessageFocus) and nothing already regainedFocussed
		 * (nextMessageRegainedFocus), _then_ this message will be regainedFocus.
		 */
		if (!replayRemaining && content.postProcessContent && content.chat.isGroupChat && adium.interfaceController.activeChat == content.chat
			&& !nextMessageFocus && nextMessageRegainedFocus) {
			
			nextMessageRegainedFocus = NO;
			[content addDisplayClass:@"regainedFocus"];
		}
		
		//Add the content object, and count it in its group
		[self _appendContent:content 
					 similar:similar
   willAddMoreContentObjects:willAddMoreContentObjects
		  replaceLastContent:replaceLastContent];
		NSUInteger groupSize = [[shownGroupSizes lastObject] unsignedIntegerValue];
		[shownGroupSizes replaceObjectAtIndex:shownGroupSizes.count - 1 withObject:@(groupSize + 1)];
	}

	[previousContent release]; previousContent = [content retain];
}

/*!
 * @brief Append a content object
 */
- (void)_appendContent:(AIContentObject *)content similar:(BOOL)contentIsSimilar willAddMoreContentObjects:(BOOL)willAddMoreContentObjects replaceLastContent:(BOOL)replaceLastContent
{
	BOOL startsGroup = NO;
	[self queueScript:[messageStyle scriptForAppendingContent:content
													   similar:contentIsSimilar
									 willAddMoreContentObjects:willAddMoreContentObjects
											replaceLastContent:replaceLastContent
												   leadingHTML:[webView markCommentsForNextMessage]
												   startsGroup:&startsGroup]];
	NSString *placeMarks = [webView scriptForPlacingMarks];
	if (placeMarks) [self queueScript:placeMarks];
	if (startsGroup || !shownGroupSizes.count) [shownGroupSizes addObject:@0];
}

#pragma mark Topics
/*!
 * @brief Force a topic update.
 *
 * We have to filter this ourself because, if the topic is blank, the content controller will never show it to us.
 */
- (void)updateTopic
{
	NSAttributedString *topic = [NSAttributedString stringWithString:([chat valueForProperty:KEY_TOPIC] ?: @"")];
	
	AIContentTopic *contentTopic = [AIContentTopic topicInChat:chat
													withSource:[chat valueForProperty:KEY_TOPIC_SETTER]
												   destination:nil
														  date:[NSDate date]
													   message:topic];
	
	// In case this topic is blank, we have to filter this ourself; the content controller will drop it.
	contentTopic.message = [adium.contentController filterAttributedString:topic usingFilterType:AIFilterDisplay direction:AIFilterIncoming context:contentTopic];
	
	[self enqueueContentObject:contentTopic];
}

//WebView Delegates ----------------------------------------------------------------------------------------------------
#pragma mark Webview delegates

- (void)webViewIsReady{
	webViewIsReady = YES;
	[self setIsGroupChat:chat.isGroupChat];
	[self flushScripts];
	[self processQueuedContent];
	
	// force the window to redisplay, otherwise the shadow will not draw properly with transparent message views 
	NSWindow *win = [webView window];
	[win invalidateShadow];
	[win display];
}

/*!
 * @brief The file behind an image in the view, if it is an image Fadim may show
 */
- (NSURL *)fileURLForImageURL:(NSURL *)imageURL
{
	NSString *path = FDPathForMessageViewURL(imageURL);
	if (!path || ![[FDMessageViewResources sharedResources] canServePath:path]) return nil;
	if (![[UTType typeWithFilenameExtension:[path pathExtension]] conformsToType:UTTypeImage]) return nil;
	return [NSURL fileURLWithPath:path];
}

- (void)openImage:(id)sender
{
	NSURL	*imageURL = [sender representedObject];
	[[NSWorkspace sharedWorkspace] openURL:imageURL];
}

- (void)saveImageAs:(id)sender
{
	NSURL		*imageURL = [sender representedObject];
	NSString	*path = [imageURL path];
	
	NSSavePanel *savePanel = [NSSavePanel savePanel];
	savePanel.nameFieldStringValue = [path lastPathComponent];
	[savePanel beginSheetModalForWindow:[webView window] completionHandler:^(NSInteger result) {
		if (result ==  NSFileHandlingPanelOKButton) {
			[[NSFileManager defaultManager] copyItemAtURL:imageURL
													toURL:savePanel.URL
													error:nil];
		}
	}];
}

/*!
 * @brief Our own items for the webview's contextual menus, which follow WebKit's
 */
- (NSArray *)messageWebView:(FDMessageWebView *)sender menuItemsForImageURL:(NSURL *)contextImageURL
{
	NSMutableArray	*webViewMenuItems = [NSMutableArray array];
	AIListContact	*chatListObject = chat.listObject.parentContact;
	NSMenuItem		*menuItem;
	
	NSURL	*imageURL = (contextImageURL ? [self fileURLForImageURL:contextImageURL] : nil);
	if (imageURL) {
		//This is an image
		menuItem = [[NSMenuItem alloc] initWithTitle:AILocalizedString(@"Open Image", nil)
											  target:self
											  action:@selector(openImage:)
									   keyEquivalent:@""
								   representedObject:imageURL];
		[webViewMenuItems addObject:menuItem];
		[menuItem release];
		menuItem = [[NSMenuItem alloc] initWithTitle:[AILocalizedString(@"Save Image As", nil) stringByAppendingEllipsis]
											  target:self
											  action:@selector(saveImageAs:)
									   keyEquivalent:@""
								   representedObject:imageURL];
		[webViewMenuItems addObject:menuItem];
		[menuItem release];
		[webViewMenuItems addObject:[NSMenuItem separatorItem]];
	}

	NSMenu *originalMenu = nil;
	
	if (chatListObject) {
		NSArray *locations;
		if ([chatListObject isIntentionallyNotAStranger]) {
			locations = [NSArray arrayWithObjects:
				[NSNumber numberWithInteger:Context_Contact_Manage],
				[NSNumber numberWithInteger:Context_Contact_Action],
				[NSNumber numberWithInteger:Context_Contact_NegativeAction],
				[NSNumber numberWithInteger:Context_Contact_ChatAction],
				[NSNumber numberWithInteger:Context_Contact_Additions], nil];
		} else {
			locations = [NSArray arrayWithObjects:
				[NSNumber numberWithInteger:Context_Contact_Manage],
				[NSNumber numberWithInteger:Context_Contact_Action],
				[NSNumber numberWithInteger:Context_Contact_NegativeAction],
				[NSNumber numberWithInteger:Context_Contact_ChatAction],
				[NSNumber numberWithInteger:Context_Contact_Stranger_ChatAction],
				[NSNumber numberWithInteger:Context_Contact_Additions], nil];
		}
		
		originalMenu = [adium.menuController contextualMenuWithLocations:locations
														   forListObject:chatListObject
																  inChat:chat];
	} else if(chat.isGroupChat) {
		originalMenu = [adium.menuController contextualMenuWithLocations:[NSArray arrayWithObjects:
																		  [NSNumber numberWithInteger:Context_GroupChat_Manage],
																		  [NSNumber numberWithInteger:Context_GroupChat_Action], nil]
																 forChat:chat];
	}
	
	NSArray *originalItems = [[originalMenu.itemArray copy] autorelease];
	[originalMenu removeAllItems];
	[webViewMenuItems addObjectsFromArray:originalItems];

	if (webViewMenuItems.count > 0 && ![[webViewMenuItems objectAtIndex:webViewMenuItems.count-1] isSeparatorItem])
		[webViewMenuItems addObject:[NSMenuItem separatorItem]];

	//Present an option to clear the display
	menuItem = [[NSMenuItem alloc] initWithTitle:AILocalizedString(@"Clear Display", "Clears the display window for the currently open message window")
										  target:self
										  action:@selector(clearView)
								   keyEquivalent:@""];
	[webViewMenuItems addObject:menuItem];
	[menuItem release];
	
	return webViewMenuItems;
}

#pragma mark Message view

- (void)messageWebViewDocumentIsReady:(FDMessageWebView *)sender
{
	documentIsReady = YES;
	[self flushScripts];
}

- (void)messageWebViewDidFinishLoading:(FDMessageWebView *)sender
{
	if (!webViewIsReady) [self webViewIsReady];
}

/*!
 * @brief The page's process ended; draw the page again
 *
 * The messages the page showed are kept for this (up to the scrollback limit), so they come back in the same
 * order and groups, with their marks and the topic. A reader who had scrolled up is put back at the same place.
 * If the process ends again before the new page is back at that place, the place from before the first end
 * still counts: the half-drawn page's own position (often the bottom, where a new page starts) is not the reader's.
 */
- (void)messageWebViewContentProcessDidTerminate:(FDMessageWebView *)sender
{
	if (!readingPositionOwed) {
		readingAtBottom = sender.lastContentHeight - (sender.lastScrollY + sender.lastViewHeight) <= 8;
		readingPosition = sender.lastScrollY;
		readingPositionOwed = YES;
	}
	scrollToReadingPositionAfterBatch = NO;
	[self _primeWebViewAndReprocessContent:YES];
}

- (void)messageWebViewDidReturnToReadingPosition:(FDMessageWebView *)sender
{
	readingPositionOwed = NO;
}

//Dragging delegate ----------------------------------------------------------------------------------------------------
#pragma mark Dragging delegate
/*!
 * @brief If possible, return the first NSTextView in the message view's responder chain
 *
 * This is used for drag and drop behavior.
 */
- (NSTextView *)textView
{
	id	responder = [webView nextResponder];
	
	//Walkin the responder chain looking for an NSTextView
	while (responder &&
		  ![responder isKindOfClass:[NSTextView class]]) {
		responder = [responder nextResponder];
	}
	
	return responder;
}

/*!
 * @brief Dragging entered
 */
- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)sender
{
	NSPasteboard	*pasteboard = [sender draggingPasteboard];

	return ([pasteboard availableTypeFromArray:draggedTypes] ?
		   NSDragOperationCopy :
		   NSDragOperationNone);
}

/*!
* @brief Dragging updated
 */
- (NSDragOperation)draggingUpdated:(id <NSDraggingInfo>)sender
{
	return [self draggingEntered:sender];
}

/*!
 * @brief Handle a drag onto the webview
 * 
 * The drag is the textView's problem.
 */
- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender
{
	BOOL			success = NO;
	NSTextView		*textView = [self textView];

	if (textView) {
		[[webView window] makeFirstResponder:textView]; //Make it first responder
		success = [textView performDragOperation:sender];
	}
	
	return success;
}

/*!
 * @brief Pass on the prepareForDragOperation if it's not one we're handling in this class
 */
- (BOOL)prepareForDragOperation:(id <NSDraggingInfo>)sender
{
	NSPasteboard	*pasteboard = [sender draggingPasteboard];
	BOOL	success = YES;
	
	if (![self shouldHandleDragWithPasteboard:pasteboard]) {	
		NSTextView *textView = [self textView];
		if (textView) {
			success = [textView prepareForDragOperation:sender];
		}
	}
	
	return success;
}
	
/*!
 * @brief Pass on the concludeDragOperation if it's not one we're handling in this class
 */
- (void)concludeDragOperation:(id <NSDraggingInfo>)sender
{
	NSPasteboard	*pasteboard = [sender draggingPasteboard];
	
	if (![self shouldHandleDragWithPasteboard:pasteboard]) {
		NSTextView *textView = [self textView];
		if (textView) {
			[textView concludeDragOperation:sender];
		}
	}
}

/*!
 * @brief Handle drags of content we recognize
 */
- (BOOL)shouldHandleDragWithPasteboard:(NSPasteboard *)pasteboard
{
	/*
	return (![pasteboard availableTypeFromArray:[NSArray arrayWithObjects:NSTIFFPboardType,NSPDFPboardType,nil]] &&
			[pasteboard availableTypeFromArray:[NSArray arrayWithObject:NSFilenamesPboardType]]);
	 */
	return NO;
}


//User Icon masking --------------------------------------------------------------------------------------------------
//We allow messaage styles to specify masks for user icons.  This could be user to round the corners of user icons 
//or other related effects.
#pragma mark User icon masking
/*!
 * @brief Update icon masks when participating list objects change
 *
 * We want to observe attributesChanged: notifications for all objects which are participating in our chat.
 * When the list changes, remove the observers we had in place before and add observers for each object in the list
 * so we never observe for contacts not in the chat.
 */
- (void)participatingListObjectsChanged:(NSNotification *)notification
{
	NSArray			*participatingListObjects = [chat containedObjects];
	
	[[NSNotificationCenter defaultCenter] removeObserver:self
										  name:ListObject_AttributesChanged
										object:nil];
	
	for (AIListObject *listObject in participatingListObjects) {
		//Update the mask for any user which just entered the chat
		if (![objectsWithUserIconsArray containsObjectIdenticalTo:listObject]) {
			[self updateUserIconForObject:listObject];
		}
		
		//In the future, watch for changes on the parent object, since that's the icon we display
		if ([listObject isKindOfClass:[AIListContact class]]) {
			[[NSNotificationCenter defaultCenter] addObserver:self
										   selector:@selector(listObjectAttributesChanged:) 
											   name:ListObject_AttributesChanged
											 object:[(AIListContact *)listObject parentContact]];
		}
	}
	
	//Also observe our account
	if (chat.account) {
		[[NSNotificationCenter defaultCenter] addObserver:self
									   selector:@selector(listObjectAttributesChanged:) 
										   name:ListObject_AttributesChanged
										 object:chat.account];
	}

	//Remove the cache for any object no longer in the chat
	for (AIListObject *listObject in [[objectsWithUserIconsArray copy] autorelease]) {
		if ((![listObject isKindOfClass:[AIMetaContact class]] || (![participatingListObjects firstObjectCommonWithArray:[(AIMetaContact *)listObject containedObjects]])) &&
			(![listObject isKindOfClass:[AIListContact class]] || ![participatingListObjects containsObjectIdenticalTo:(AIListContact *)listObject]) &&
			!(listObject == chat.account)) {
			[self releaseCurrentWebKitUserIconForObject:listObject];
		}
	}
}

/*!
 * @brief Update icon masks when source or destination changes
 */
- (void)sourceOrDestinationChanged:(NSNotification *)notification
{
	//Update the participating contacts
	[self participatingListObjectsChanged:nil];
	
	//And update the source account
	[self updateUserIconForObject:chat.account];
	
	[self updateServiceIcon];
}

/*!
 * @brief Update the icon when a list object's icon attributes change
 */
- (void)listObjectAttributesChanged:(NSNotification *)notification
{
    AIListObject	*inObject = [notification object];
    NSSet			*keys = [[notification userInfo] objectForKey:@"Keys"];
	
	if ([keys containsObject:KEY_USER_ICON]) {
		if (inObject) {
			AIListObject	*actualObject = nil;
			AILogWithSignature(@"%@'s icon changed", inObject);
			if (chat.account == inObject) {
				//The account is the object actually in the chat
				actualObject = inObject;
			} else {
				/*
				 * We are notified of a change to the metacontact's icon. Find the contact inside the chat which we will
				 * be displaying as changed.
				 */
				
				for (AIListContact *participatingListObject in chat) {
					if ([participatingListObject parentContact] == inObject) {
						actualObject = participatingListObject;
						break;
					}
				}
			}

			if (actualObject) {
				[self userIconForObjectDidChange:actualObject];
			}

		} else {
			AILogWithSignature(@"nil object's icon changed");
			//We don't know what changed, if anything, that is relevant to our chat. Update source and destination icons.
			[self sourceOrDestinationChanged:nil];
		}
	}
}

- (void)userIconForObjectDidChange:(AIListObject *)inObject
{
	AIListObject	*iconSourceObject = ([inObject isKindOfClass:[AIListContact class]] ?
										 [(AIListContact *)inObject parentContact] :
										 inObject);
	NSString		*currentIconPath = [objectIconPathDict objectForKey:iconSourceObject.internalObjectID];
	if (currentIconPath) {
		NSString	*objectsKnownIconPath = [iconSourceObject valueForProperty:KEY_WEBKIT_USER_ICON];
		if (objectsKnownIconPath &&
			[currentIconPath isEqualToString:objectsKnownIconPath]) {
			//We're the first one to get to this object!  We get to delete the old path and remove the reference to it
			[[NSFileManager defaultManager] removeItemAtPath:currentIconPath error:NULL];
			[iconSourceObject setValue:nil
						   forProperty:KEY_WEBKIT_USER_ICON
								notify:NotifyNever];
		} else {
			/* Some other instance beat us to the punch. The object's KEY_WEBKIT_USER_ICON is right, since it doesn't match our
			 * internally tracked path.
			 */
		}
	}
	
	[self updateUserIconForObject:iconSourceObject];
}

/*!
 * @brief Remove all references to *this* chat using cached icons for an object
 *
 * If this is the last chat utilizing the cached icon, it will be deleted.
 *
 * @param inObject The object
 */
- (void)releaseCurrentWebKitUserIconForObject:(AIListObject *)inObject
{
	AIListObject	*iconSourceObject = ([inObject isKindOfClass:[AIListContact class]] ?
										 [(AIListContact *)inObject parentContact] :
										 inObject);
	NSString		*path;
	
	NSInteger chatsUsingCachedIcon = [iconSourceObject integerValueForProperty:KEY_WEBKIT_CHATS_USING_CACHED_ICON];
	chatsUsingCachedIcon--;
	[iconSourceObject setValue:[NSNumber numberWithInteger:chatsUsingCachedIcon]
					   forProperty:KEY_WEBKIT_CHATS_USING_CACHED_ICON
					   notify:NotifyNever];
	[objectsWithUserIconsArray removeObjectIdenticalTo:iconSourceObject];

	if ((chatsUsingCachedIcon <= 0) &&
		(path = [iconSourceObject valueForProperty:KEY_WEBKIT_USER_ICON])) {
		[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
		[iconSourceObject setValue:nil
								   forProperty:KEY_WEBKIT_USER_ICON
								   notify:NotifyNever];
	}

	[objectIconPathDict removeObjectForKey:iconSourceObject.internalObjectID];
}

/*!
 * @brief Remove all references to *this* chat using cached icons for all involved objects
 */
- (void)releaseAllCachedIcons
{
	for (AIListObject *listObject in [[objectsWithUserIconsArray copy] autorelease]) {
		[self releaseCurrentWebKitUserIconForObject:listObject];
	}
}

/*!
 * @brief Generate an updated masked user icon for the passed list object
 */
- (void)updateUserIconForObject:(AIListObject *)inObject
{
	AIListObject		*iconSourceObject = ([inObject isKindOfClass:[AIListContact class]] ?
											 [(AIListContact *)inObject parentContact] :
											 inObject);
	NSImage				*userIcon;
	NSString			*oldWebKitUserIconPath = nil;
	NSString			*webKitUserIconPath = nil;
	NSImage				*webKitUserIcon;
	
	/*
	 * We probably already have a userIcon waiting for us, the active display icon; use that
	 * rather than loading one from disk.
	 */
	if (!(userIcon = [iconSourceObject userIcon])) {
		//If that's not the case, try using the UserIconPath
		NSString *userIconPath = [iconSourceObject valueForProperty:@"UserIconPath"];
		if (userIconPath)
			userIcon = [[[NSImage alloc] initWithContentsOfFile:userIconPath] autorelease];
	}

	if (userIcon) {
		if ([messageStyle userIconMask]) {
			//Apply the mask if the style has one
			AILogWithSignature(@"Masking %@'s icon", inObject);
			//XXX Using multiple styles at once, one of which has a user icon mask, would lead to odd behavior
			webKitUserIcon = [[[messageStyle userIconMask] copy] autorelease];
			[webKitUserIcon lockFocus];
			[userIcon drawInRect:NSMakeRect(0,0,[webKitUserIcon size].width,[webKitUserIcon size].height)
						fromRect:NSMakeRect(0,0,[userIcon size].width,[userIcon size].height)
					   operation:NSCompositeSourceIn
						fraction:1.0f];
			[webKitUserIcon unlockFocus];
		} else {
			//Otherwise, just use the icon as-is
			webKitUserIcon = userIcon;
		}

		oldWebKitUserIconPath = [objectIconPathDict objectForKey:iconSourceObject.internalObjectID];		
		webKitUserIconPath = [iconSourceObject valueForProperty:KEY_WEBKIT_USER_ICON];
		if (!webKitUserIconPath) {
			/* If the image doesn't know a path to use, write it out and set it.
			 *
			 * Writing the icon out is necessary for webkit to be able to use it; it also guarantees that there won't be
			 * any animation, which is good since animation in the message view is slow and annoying.
			 *
			 * Only write out the icon if the object doesn't already have one
			 */				
			webKitUserIconPath = [self _webKitUserIconPathForObject:iconSourceObject];
			if ([[webKitUserIcon PNGRepresentation] writeToFile:webKitUserIconPath
													 atomically:YES]) {
				[iconSourceObject setValue:webKitUserIconPath
										   forProperty:KEY_WEBKIT_USER_ICON
										   notify:NO];
			} else {
				AILogWithSignature(@"Warning: Could not write out icon to %@", webKitUserIconPath);
			}
		}

		
		AILogWithSignature(@"%@'s oldWebKitUserIconPath %@, webKitUserIconPath now %@", inObject, oldWebKitUserIconPath, webKitUserIconPath);

		//Make sure it's known that this user has been handled
		if (![objectsWithUserIconsArray containsObjectIdenticalTo:iconSourceObject]) {
			[objectsWithUserIconsArray addObject:iconSourceObject];

			//Keep track of this chat using the icon
			[iconSourceObject setValue:[NSNumber numberWithInteger:([iconSourceObject integerValueForProperty:KEY_WEBKIT_CHATS_USING_CACHED_ICON] + 1)]
									   forProperty:KEY_WEBKIT_CHATS_USING_CACHED_ICON
									   notify:NotifyNever];
		}
		
		if (!webKitUserIconPath) webKitUserIconPath = @"";

		[objectIconPathDict setObject:webKitUserIconPath
							   forKey:iconSourceObject.internalObjectID];
    }
}

- (void)updateServiceIcon
{
	NSString *serviceIconPath = [AIServiceIcons pathForServiceIconForServiceID:chat.account.service.serviceID 
																type:AIServiceIconLarge];
	if (!serviceIconPath) return;
	
	[self queueScript:[NSString stringWithFormat:@"document.querySelectorAll('.serviceIcon').forEach(function (i) { i.src = %@; });",
					   FDJavaScriptString(FDMessageViewURLStringForPath(serviceIconPath))]];
}

- (void)customEmoticonUpdated:(NSNotification *)inNotification
{
	AIEmoticon	*emoticon = [[inNotification userInfo] objectForKey:@"AIEmoticon"];
	NSString	*textEquivalent = [[emoticon textEquivalents] objectAtIndex:0];
	NSString	*path = [emoticon path];
	NSSize		emoticonSize = [[emoticon image] size];
	if (!textEquivalent || !path) return;

	[self queueScript:[NSString stringWithFormat:
		@"var updated = false;"
		@"document.querySelectorAll('img').forEach(function (img) {"
		@"  if (img.className === 'emoticon' && img.getAttribute('alt') === %@) { img.src = %@; img.width = %d; img.height = %d; updated = true; }"
		@"});"
		@"if (updated && window.alignChat) alignChat(window.nearBottom ? !!nearBottom() : false);",
		FDJavaScriptString(textEquivalent), FDJavaScriptString(FDMessageViewURLStringForPath(path)),
		(int)emoticonSize.width, (int)emoticonSize.height]];
}

/*!
 * @brief Returns the path the background image given a unique ID
 */
- (NSString *)_webKitBackgroundImagePathForUniqueID:(NSInteger)uniqueID
{
	NSString	*filename = [NSString stringWithFormat:@"%@-WebkitBGImage-%ld.png", TEMPORARY_FILE_PREFIX, (long)uniqueID];
	return [[adium cachesPath] stringByAppendingPathComponent:filename];
}

/*!
 * @brief Returns the path to the list object's masked user icon
 */
- (NSString *)_webKitUserIconPathForObject:(AIListObject *)inObject
{
	NSString	*filename = [NSString stringWithFormat:@"%@-%@%@.png", TEMPORARY_FILE_PREFIX, inObject.internalObjectID, [NSString randomStringOfLength:5]];
	return [[adium cachesPath] stringByAppendingPathComponent:filename];
}

#pragma mark Topic editing
- (void)messageWebView:(FDMessageWebView *)sender didEditTopic:(NSString *)html
{
	NSString *topicChange = [[AIHTMLDecoder decodeHTML:html] string];
	
	NSTextView *textView = [self textView];
	if (textView) {
		[[webView window] makeFirstResponder:textView]; //Make it first responder
	}
	
	// Update the topic div in case the user doesn't have permission to change it.
	[self updateTopic];
	
	// Tell the chat to set the topic, unless it is the topic already: every change is announced to the channel.
	NSString *currentTopic = [chat valueForProperty:KEY_TOPIC] ?: @"";
	if (![topicChange isEqualToString:currentTopic])
		[chat setTopic:topicChange];
}

#pragma mark Marks
- (void)markForFocusChange
{
	[webView removeMarkWithIdentifier:@"focus"];
	[replayMarks filterUsingPredicate:[NSPredicate predicateWithFormat:@"identifier != %@", @"focus"]];
	for (AIContentObject *content in storedContentObjects) {
		for (NSString *focusClass in [NSArray arrayWithObjects:@"focus", @"firstFocus", @"lastFocus", @"regainedFocus", nil])
			[content removeDisplayClass:focusClass];
	}
	[lastFocusContent release]; lastFocusContent = nil;
	
	// The next message being inserted needs to add a mark.
	nextMessageFocus = YES;
	nextMessageRegainedFocus = NO;
	
	// Also remove .regainedFocus. By definition this should _not_ have class .focus too.
	[self queueScript:[NSString stringWithFormat:FDEveryMessageScript, @"'.focus, .regainedFocus'",
					   @"n.classList.remove('focus', 'firstFocus', 'lastFocus', 'regainedFocus');"]];
}

- (void)addMark
{
	[webView addMarkWithIdentifier:nil color:[NSColor greenColor]];
	[self _recordReplayMarkWithIdentifier:nil color:[NSColor greenColor]];
}

- (void)jumpToPreviousMark
{
	[webView jumpToPreviousMark];
}

- (BOOL)previousMarkExists
{
	return [webView previousMarkExists];
}

- (void)jumpToNextMark
{
	[webView jumpToNextMark];
}

- (BOOL)nextMarkExists
{
	return [webView nextMarkExists];
}

- (void)jumpToFocusMark
{
	[webView jumpToFocusMark];
}

- (BOOL)focusMarkExists
{
	return [webView focusMarkExists];
}

@end
