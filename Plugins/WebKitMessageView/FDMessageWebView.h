/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A JavaScript string literal for any string, quotes included.
NSString *FDJavaScriptString(NSString * _Nullable string);

@class FDMessageWebView;

/// What the message view tells its controller. Every method is called on the main thread.
@protocol FDMessageWebViewDelegate <NSObject>
/// DOMContentLoaded fired in the page.
- (void)messageWebViewDocumentIsReady:(FDMessageWebView *)webView;
/// The page and everything it loads have loaded.
- (void)messageWebViewDidFinishLoading:(FDMessageWebView *)webView;
/// The process that draws the page ended (it crashed, or the system reclaimed it); the page is gone.
- (void)messageWebViewContentProcessDidTerminate:(FDMessageWebView *)webView;
/// A page drawn again after that has scrolled back to the reader's place; lastScrollY is now where it is.
- (void)messageWebViewDidReturnToReadingPosition:(FDMessageWebView *)webView;
/// The user finished editing the topic (Return, or focus left it). The HTML is what the topic now holds.
- (void)messageWebView:(FDMessageWebView *)webView didEditTopic:(NSString *)html;
/// Items to show after WebKit's own, for a context menu on an image (imageURL) or anywhere else (nil).
/// Nil shows no menu at all.
- (nullable NSArray<NSMenuItem *> *)messageWebView:(FDMessageWebView *)webView menuItemsForImageURL:(nullable NSURL *)imageURL;
@optional
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender;
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender;
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender;
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender;
- (void)concludeDragOperation:(nullable id<NSDraggingInfo>)sender;
@end

/// The chat transcript: a WKWebView that loads only Fadim's own files, forwards typing and drops to the
/// message entry field, and draws the jump marks (mentions, where focus was lost) beside the scroller.
@interface FDMessageWebView : WKWebView

- (instancetype)initWithFrame:(NSRect)frame;

@property (nonatomic, weak, nullable) id<FDMessageWebViewDelegate> messageDelegate;

/// Drops go to the delegate when YES (the default), and nowhere when NO.
@property (nonatomic) BOOL allowsDragAndDrop;
/// Typing goes to the next responder (the entry field) when YES (the default).
@property (nonatomic) BOOL shouldForwardEvents;
/// A transparent view lets the window behind show through.
@property (nonatomic, getter=isTransparent) BOOL transparent;

- (void)setFontFamily:(NSString *)family;
- (void)setDefaultFontSize:(NSInteger)size;

/// Runs scripts in order; nothing comes back.
- (void)runScript:(NSString *)script;

#pragma mark Marks
/// Adds a mark where the next message drawn starts; until that message comes it stands at the end of the
/// page. The color may be nil for a plain mark.
///
/// A mark is anchored by a comment at the start of its message's HTML, so it stays with the message
/// when the page is resized, its lines wrap again or older messages leave the top, and goes with it.
- (void)addMarkWithIdentifier:(nullable NSString *)identifier color:(nullable NSColor *)color;
/// The comments that anchor the marks waiting for a message, to begin that message's HTML (empty if none).
/// The marks are then placed: run scriptForPlacingMarks after the script that appends the message.
- (NSString *)markCommentsForNextMessage;
/// Finds the comments given out by the last markCommentsForNextMessage in the page; nil if there were none.
- (nullable NSString *)scriptForPlacingMarks;
- (void)removeMarkWithIdentifier:(NSString *)identifier;
- (void)removeAllMarks;
@property (nonatomic, readonly) BOOL previousMarkExists;
@property (nonatomic, readonly) BOOL nextMarkExists;
@property (nonatomic, readonly) BOOL focusMarkExists;
- (void)jumpToPreviousMark;
- (void)jumpToNextMark;
- (void)jumpToFocusMark;
/// The marks as y positions in the page, top to bottom, as the page last reported them; for tests.
@property (nonatomic, readonly) NSArray<NSNumber *> *markLocations;

/// Where the page was last scrolled, how tall it was and how much of it showed, as it last reported;
/// they outlive the page's process.
@property (nonatomic, readonly) CGFloat lastScrollY;
@property (nonatomic, readonly) CGFloat lastContentHeight;
@property (nonatomic, readonly) CGFloat lastViewHeight;

/// Scrolls the transcript, for keys pressed in the entry field.
- (void)pageUp:(nullable id)sender;
- (void)pageDown:(nullable id)sender;

@end

NS_ASSUME_NONNULL_END
