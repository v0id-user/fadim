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

#import <Adium/AIInterfaceControllerProtocol.h>
#import <AIUtilities/AIOSCompatibility.h>
#import "FDMessageWebView.h"

@class AIWebKitMessageViewPlugin, AIWebkitMessageViewStyle, AIContentObject, AIMetaContact, AIChat, AIContentObject;

/*!
 *	@class AIWebKitMessageViewController AIWebKitMessageViewController.h
 *	@brief Main class for the webkit message view. Most of the good stuff happens here
 */
@interface AIWebKitMessageViewController : NSObject <AIMessageDisplayController, NSDraggingDestination, FDMessageWebViewDelegate> {
	id							plugin;
	FDMessageWebView			*webView;
	AIChat						*chat;
	BOOL						shouldReflectPreferenceChanges;
	BOOL						isUpdatingWebViewForCurrentPreferences;

	//Content processing
	AIContentObject				*previousContent;
	NSUInteger					consecutiveContentCount;
	NSMutableArray				*contentQueue;
	NSMutableArray				*storedContentObjects;	// What the page shows, oldest first, to draw it again
	NSMutableArray				*shownGroupSizes;		// How many of those each group in the page holds
	NSUInteger					replayRemaining;		// Stored messages still to be drawn again
	NSMutableArray				*replayMarks;			// Marks other than mentions, by the message they precede
	AIContentObject				*lastFocusContent;
	BOOL						readingPositionOwed;	// A page drawn again has yet to say it is back at the reader's place
	BOOL						readingAtBottom;		// That place is the bottom; else readingPosition
	BOOL						scrollToReadingPositionAfterBatch;
	CGFloat						readingPosition;
	BOOL						webViewIsReady;
	BOOL						documentIsReady;	// Is DOM ready?
	NSMutableString				*pendingScript;		// Runs, in order, once the page is ready
	BOOL						scriptFlushScheduled;
	
	//Style & Variant
	AIWebkitMessageViewStyle	*messageStyle;
	NSString					*activeStyle;
	NSString					*preferenceGroup;
	
	//User icon masking
	NSImage						*imageMask;
	NSMutableArray				*objectsWithUserIconsArray;
	NSMutableDictionary			*objectIconPathDict;
	
	//Focus tracking
	BOOL						nextMessageFocus;
	BOOL                        nextMessageRegainedFocus;
}

/*!
 *	@brief Create a new message view controller
 */
+ (AIWebKitMessageViewController *)messageDisplayControllerForChat:(AIChat *)inChat withPlugin:(AIWebKitMessageViewPlugin *)inPlugin;

/*!
 *	@brief Print the whole transcript
 */
- (void)adiumPrint:(id)sender;

//Webview
/*!
 *	@return  the view which should be inserted into the message window 
 */
@property (readonly, nonatomic) FDMessageWebView *messageView;
@property (readonly, nonatomic) NSView *messageScrollView;
@property (readonly, nonatomic) AIWebkitMessageViewStyle *messageStyle;

/*!
 *	@brief Clears the view from displayed messages
 *
 *	Implements the method defined in protocol AIMessageDisplayController
 */
- (void)clearView;

/*!
 *	@brief Enable or disable updating to reflect preference changes
 *
 *	When disabled, the view will not update when a preferece changes that would require rebuilding the views content
 */
- (void)setShouldReflectPreferenceChanges:(BOOL)inValue;


- (void)preferencesChangedForGroup:(NSString *)group key:(NSString *)key object:(AIListObject *)object
					preferenceDict:(NSDictionary *)prefDict firstTime:(BOOL)firstTime;

@end
