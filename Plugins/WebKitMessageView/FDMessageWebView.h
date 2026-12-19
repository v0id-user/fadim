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
/// A script that records a mark at the end of the page as it is when the script runs. Run it just before
/// the script that appends the message the mark is for. The color may be nil for a plain mark.
- (NSString *)scriptForMarkWithIdentifier:(nullable NSString *)identifier color:(nullable NSColor *)color;
/// Records a mark at the end of the page now.
- (void)addMarkWithIdentifier:(nullable NSString *)identifier color:(nullable NSColor *)color;
- (void)removeMarkWithIdentifier:(NSString *)identifier;
- (void)removeAllMarks;
@property (nonatomic, readonly) BOOL previousMarkExists;
@property (nonatomic, readonly) BOOL nextMarkExists;
@property (nonatomic, readonly) BOOL focusMarkExists;
- (void)jumpToPreviousMark;
- (void)jumpToNextMark;
- (void)jumpToFocusMark;
/// The marks as y positions in the page, for tests.
@property (nonatomic, readonly) NSArray<NSNumber *> *markLocations;

/// Scrolls the transcript, for keys pressed in the entry field.
- (void)pageUp:(nullable id)sender;
- (void)pageDown:(nullable id)sender;

@end

NS_ASSUME_NONNULL_END
