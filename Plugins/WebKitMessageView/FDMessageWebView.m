/*
 * Fadim is free software; you can redistribute it and/or modify it under the terms of the GNU General
 * Public License as published by the Free Software Foundation; either version 2 of the License, or (at
 * your option) any later version. See License.txt at the top of the source tree.
 */

#import "FDMessageWebView.h"
#import "FDMessageViewResources.h"

NSString *FDJavaScriptString(NSString *string)
{
	NSData *json = [NSJSONSerialization dataWithJSONObject:(string ?: @"") options:NSJSONWritingFragmentsAllowed error:NULL];
	return json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"\"\"";
}

// Runs in the page, where message styles expect window.client. Styles are trusted the way any installed
// code is, so nothing posted here can reach the network: it logs, notes that the page loaded, and reports
// how far the page is scrolled and where its marks are.
//
// A mark is a comment, <!--fadim-mark N-->, at the start of the message it marks; it is where the first
// element after it starts. A mark whose comment left the page went with its message.
static NSString * const FDPageScript = @""
"(function () {\n"
"  'use strict';\n"
"  var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.fadim;\n"
"  function post(message) { if (handler) { try { handler.postMessage(message); } catch (e) {} } }\n"
"  var jumpY = -1, pending = false, lastReport = 0, marks = new Map();\n"
"  function waiting(node) { return !!(window.coalescedHTML && node.getRootNode() === window.coalescedHTML.fragment); }\n"
"  function markY(comment) {\n"
"    for (var n = comment.nextSibling; n; n = n.nextSibling)\n"
"      if (n.nodeType === Node.ELEMENT_NODE && n.id !== 'insert') return n.getBoundingClientRect().top + window.scrollY;\n"
"    for (var p = comment.previousSibling; p; p = p.previousSibling)\n"
"      if (p.nodeType === Node.ELEMENT_NODE) return p.getBoundingClientRect().bottom + window.scrollY;\n"
"    return comment.parentNode.getBoundingClientRect().top + window.scrollY;\n"
"  }\n"
"  function report(restored) {\n"
"    pending = false;\n"
"    lastReport = Date.now();\n"
"    var body = document.body, root = document.documentElement, placed = {}, gone = [];\n"
"    marks.forEach(function (comment, token) {\n"
"      if (comment.isConnected) placed[token] = markY(comment);\n"
"      else if (!waiting(comment)) { gone.push(token); marks.delete(token); }\n"
"    });\n"
"    post({type: 'scroll', y: window.scrollY, view: window.innerHeight, jumped: window.scrollY === jumpY,\n"
"          height: Math.max(body ? body.scrollHeight : 0, root ? root.scrollHeight : 0), marks: placed, gone: gone,\n"
"          restored: restored === true});\n"
"  }\n"
"  // At most one report every 50 ms. A timer, not an animation frame: a view behind other windows draws\n"
"  // no frames, and its last report is where the view goes back to if its process ends.\n"
"  function later() {\n"
"    var wait = 50 - (Date.now() - lastReport);\n"
"    if (wait <= 0) report();\n"
"    else if (!pending) { pending = true; window.setTimeout(report, wait); }\n"
"  }\n"
"  window.__fadimReport = report;\n"
"  // The comments are in the message just appended: at the end of the messages waiting to be grouped, or\n"
"  // else of the page, after its last group starts.\n"
"  window.__fadimPlace = function (tokens) {\n"
"    var want = new Map(tokens.map(function (t) { return ['fadim-mark ' + t, t]; }));\n"
"    var chat = document.getElementById('Chat');\n"
"    [window.coalescedHTML && window.coalescedHTML.fragment, chat].forEach(function (root) {\n"
"      if (!root || !want.size) return;\n"
"      var last = root; while (last.lastChild) last = last.lastChild;\n"
"      var walker = document.createTreeWalker(root, NodeFilter.SHOW_COMMENT);\n"
"      walker.currentNode = last;\n"
"      for (var node = last.nodeType === Node.COMMENT_NODE ? last : walker.previousNode(); node && want.size; node = walker.previousNode()) {\n"
"        if (want.has(node.data)) { marks.set(want.get(node.data), node); want.delete(node.data); }\n"
"        else if (root === chat && node.data === 'fadim-group') break;\n"
"      }\n"
"    });\n"
"    later();\n"
"  };\n"
"  window.__fadimForget = function (tokens) { tokens.forEach(function (t) { marks.delete(t); }); };\n"
"  window.__fadimJumpTo = function (y) { window.scrollTo(0, y); jumpY = window.scrollY; report(); };\n"
"  window.__fadimScroll = function (how) {\n"
"    var page = Math.max(40, window.innerHeight - 40);\n"
"    if (how === 'top') window.scrollTo(0, 0);\n"
"    else if (how === 'bottom') window.scrollTo(0, document.documentElement.scrollHeight);\n"
"    else window.scrollBy(0, {up: -40, down: 40, pageUp: -page, pageDown: page}[how] || 0);\n"
"  };\n"
"  window.addEventListener('scroll', later, {passive: true});\n"
"  window.addEventListener('resize', later, {passive: true});\n"
"  window.client = {\n"
"    debugLog: function (message) { post({type: 'log', text: String(message)}); },\n"
"    zoomImage: function (img) {\n"
"      var name = img.className;\n"
"      if (name.indexOf('fullSizeImage') !== -1) img.className = name.replace(/fullSizeImage/g, 'scaledToFitImage');\n"
"      else if (name.indexOf('scaledToFitImage') !== -1) img.className = name.replace(/scaledToFitImage/g, 'fullSizeImage');\n"
"      else return false;\n"
"      if (typeof window.alignChat === 'function') window.alignChat(true);\n"
"      return true;\n"
"    },\n"
"    $_setDocumentReady: function () { post({type: 'ready'}); }\n"
"  };\n"
"  document.addEventListener('DOMContentLoaded', function () {\n"
"    post({type: 'ready'});\n"
"    report();\n"
"    // Marks move when anything above them changes size: an image loading, lines wrapping again.\n"
"    var chat = document.getElementById('Chat');\n"
"    if (chat && window.ResizeObserver) new ResizeObserver(later).observe(chat);\n"
"  }, false);\n"
"})();\n";

// Runs in a world of its own, out of reach of the page's scripts, and tells Fadim which image a context
// menu is for and when the user edits the topic. A topic edit counts only when it began with a
// double-click of the user's own: a script in the page can focus and blur the topic, but its events
// are not trusted, so it cannot make Fadim send a TOPIC command.
static NSString * const FDBridgeScript = @""
"(function () {\n"
"  'use strict';\n"
"  var handler = window.webkit.messageHandlers.fadimBridge;\n"
"  function post(message) { try { handler.postMessage(message); } catch (e) {} }\n"
"  function topic(node) { return node && node.id === 'topicEdit' ? node : null; }\n"
"  var userEdit = null;\n"
"  document.addEventListener('dblclick', function (event) {\n"
"    var node = event.target;\n"
"    while (node && !topic(node)) node = node.parentNode;\n"
"    userEdit = event.isTrusted ? node : null;\n"
"  }, true);\n"
"  document.addEventListener('contextmenu', function (event) {\n"
"    var node = event.target;\n"
"    while (node && node.nodeName !== 'IMG') node = node.parentNode;\n"
"    post({type: 'contextmenu', image: node ? node.src : null});\n"
"  }, true);\n"
"  document.addEventListener('keydown', function (event) {\n"
"    var edit = topic(event.target);\n"
"    if (edit && event.key === 'Enter') { event.preventDefault(); edit.blur(); }\n"
"  }, true);\n"
"  document.addEventListener('focusin', function (event) {\n"
"    if (topic(event.target)) post({type: 'editing', editing: true});\n"
"  }, true);\n"
"  document.addEventListener('focusout', function (event) {\n"
"    var edit = topic(event.target);\n"
"    if (!edit) return;\n"
"    post({type: 'editing', editing: false});\n"
"    var byUser = edit === userEdit;\n"
"    userEdit = null;\n"
"    if (edit.isContentEditable) { edit.removeAttribute('contentEditable'); if (byUser) post({type: 'topic', html: edit.innerHTML}); }\n"
"  }, true);\n"
"})();\n";

static WKContentWorld *FDBridgeWorld(void)
{
	static WKContentWorld *world;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ world = [WKContentWorld worldWithName:@"Fadim"]; });
	return world;
}

/// WKWebView answers the editing commands without declaring them.
@interface WKWebView (FDEditingCommands)
- (void)paste:(id)sender;
@end

#pragma mark - Script messages

/// WKUserContentController keeps its handlers; this one holds the view weakly so the view can go away.
@interface FDScriptMessageProxy : NSObject <WKScriptMessageHandler>
@property (nonatomic, weak) FDMessageWebView *webView;
@end

@interface FDMessageWebView () <WKNavigationDelegate, WKUIDelegate>
- (void)didReceiveScriptMessage:(WKScriptMessage *)message;
@end

@implementation FDScriptMessageProxy
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
{
	[self.webView didReceiveScriptMessage:message];
}
@end

#pragma mark - Marks

/// Draws the marks as lines across the scroller's track. It takes no clicks.
@interface FDMarksView : NSView
@property (nonatomic, copy) NSArray<NSDictionary *> *marks;
@property (nonatomic) CGFloat contentHeight;
@property (nonatomic) CGFloat viewHeight;
@end

@implementation FDMarksView

- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }

- (void)drawRect:(NSRect)dirtyRect
{
	if (!self.marks.count || self.contentHeight <= self.viewHeight || self.contentHeight <= 0) return;
	CGFloat scale = NSHeight(self.bounds) / self.contentHeight;
	CGFloat width = NSWidth(self.bounds);
	for (NSDictionary *mark in self.marks) {
		NSColor *color = mark[@"color"];
		CGFloat y = round([mark[@"y"] doubleValue] * scale) + 0.5;
		NSBezierPath *line = [NSBezierPath bezierPath];
		[line moveToPoint:NSMakePoint(0, y)];
		[line lineToPoint:NSMakePoint(width, y)];
		line.lineWidth = color ? 2 : 1;
		[(color ?: NSColor.secondaryLabelColor) set];
		[line stroke];
	}
}

@end

#pragma mark - The view

@implementation FDMessageWebView {
	FDMarksView *_marksView;
	NSMutableArray<NSMutableDictionary *> *_marks;
	NSMutableArray<NSNumber *> *_waitingMarks, *_placingMarks;
	NSInteger _nextMarkToken;
	CGFloat _scrollY, _contentHeight, _viewHeight;
	NSNumber *_currentMarkToken;
	// The page now loading or shown. Word from a page before it (a late "ready" or finished load from a page
	// whose process just ended) is not about this one.
	WKNavigation *_pageNavigation;
	NSURL *_pageURL;
	NSURL *_contextImageURL;
	BOOL _editingTopic;
}

+ (WKWebViewConfiguration *)messageViewConfiguration
{
	static WKWebsiteDataStore *store;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ store = [WKWebsiteDataStore nonPersistentDataStore]; });

	WKWebViewConfiguration *configuration = [[WKWebViewConfiguration alloc] init];
	configuration.websiteDataStore = store;
	[configuration setURLSchemeHandler:[FDMessageViewResources sharedResources] forURLScheme:FDMessageViewURLScheme];
	configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
	configuration.allowsAirPlayForMediaPlayback = NO;
	configuration.preferences.javaScriptCanOpenWindowsAutomatically = NO;
	configuration.preferences.fraudulentWebsiteWarningEnabled = NO;
	configuration.preferences.shouldPrintBackgrounds = YES;
	return configuration;
}

- (instancetype)initWithFrame:(NSRect)frame
{
	WKWebViewConfiguration *configuration = [[self class] messageViewConfiguration];
	if ((self = [super initWithFrame:frame configuration:configuration])) {
		_allowsDragAndDrop = YES;
		_shouldForwardEvents = YES;
		_marks = [NSMutableArray array];
		_waitingMarks = [NSMutableArray array];
		_placingMarks = [NSMutableArray array];

		FDScriptMessageProxy *proxy = [[FDScriptMessageProxy alloc] init];
		proxy.webView = self;
		WKUserContentController *content = configuration.userContentController;
		[content addUserScript:[[WKUserScript alloc] initWithSource:FDPageScript injectionTime:WKUserScriptInjectionTimeAtDocumentStart
		                                           forMainFrameOnly:YES]];
		[content addUserScript:[[WKUserScript alloc] initWithSource:FDBridgeScript injectionTime:WKUserScriptInjectionTimeAtDocumentStart
		                                           forMainFrameOnly:YES inContentWorld:FDBridgeWorld()]];
		[content addScriptMessageHandler:proxy contentWorld:WKContentWorld.pageWorld name:@"fadim"];
		[content addScriptMessageHandler:proxy contentWorld:FDBridgeWorld() name:@"fadimBridge"];

		self.navigationDelegate = self;
		self.UIDelegate = self;
		self.allowsBackForwardNavigationGestures = NO;
		self.allowsMagnification = NO;
		// A link preview would load the page; the message view loads nothing from the network.
		self.allowsLinkPreview = NO;

		CGFloat width = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
		_marksView = [[FDMarksView alloc] initWithFrame:NSMakeRect(NSWidth(frame) - width, 0, width, NSHeight(frame))];
		_marksView.autoresizingMask = NSViewMinXMargin | NSViewHeightSizable;
		[self addSubview:_marksView positioned:NSWindowAbove relativeTo:nil];
	}
	return self;
}

- (void)dealloc
{
	[self.configuration.userContentController removeAllScriptMessageHandlers];
}

- (void)didAddSubview:(NSView *)subview
{
	[super didAddSubview:subview];
	// Keep the marks above whatever WebKit adds.
	if (_marksView && subview != _marksView && _marksView.superview == self)
		[self addSubview:_marksView positioned:NSWindowAbove relativeTo:nil];
}

#pragma mark Appearance

- (void)setTransparent:(BOOL)transparent
{
	_transparent = transparent;
	[self setValue:@(!transparent) forKey:@"drawsBackground"];
	self.underPageBackgroundColor = transparent ? NSColor.clearColor : NSColor.whiteColor;
	if (self.window) self.window.opaque = !transparent;
}

- (void)viewDidMoveToWindow
{
	[super viewDidMoveToWindow];
	NSWindow *window = self.window;
	if (window) {
		window.opaque = !_transparent;
		SEL noShadow = NSSelectorFromString(@"_setContentHasShadow:");
		if ([window respondsToSelector:noShadow]) {
			void (*send)(id, SEL, BOOL) = (void (*)(id, SEL, BOOL))[window methodForSelector:noShadow];
			send(window, noShadow, NO);
		}
	}
}

/// WKPreferences sets fonts only through these private setters; a missing one leaves WebKit's default.
static void FDSetPreference(WKPreferences *preferences, NSString *selectorName, id value)
{
	SEL selector = NSSelectorFromString(selectorName);
	if (![preferences respondsToSelector:selector]) return;
	void (*send)(id, SEL, id) = (void (*)(id, SEL, id))[preferences methodForSelector:selector];
	send(preferences, selector, value);
}

- (void)setFontFamily:(NSString *)family
{
	if (!family.length) return;
	WKPreferences *preferences = self.configuration.preferences;
	for (NSString *setter in @[@"_setStandardFontFamily:", @"_setFixedPitchFontFamily:", @"_setSerifFontFamily:", @"_setSansSerifFontFamily:"])
		FDSetPreference(preferences, setter, family);
}

- (void)setDefaultFontSize:(NSInteger)size
{
	SEL selector = NSSelectorFromString(@"_setDefaultFontSize:");
	WKPreferences *preferences = self.configuration.preferences;
	if (size <= 0 || ![preferences respondsToSelector:selector]) return;
	void (*send)(id, SEL, NSUInteger) = (void (*)(id, SEL, NSUInteger))[preferences methodForSelector:selector];
	send(preferences, selector, (NSUInteger)size);
}

#pragma mark Scripts

- (void)runScript:(NSString *)script
{
	if (!script.length) return;
	// "void 0" keeps a script that ends in a DOM node from failing for its result.
	[self evaluateJavaScript:[script stringByAppendingString:@"\n;void 0;"] completionHandler:^(id result, NSError *error) {
		if (error) NSLog(@"Message view script failed: %@", error.userInfo[@"WKJavaScriptExceptionMessage"] ?: error.localizedDescription);
	}];
}

- (void)didReceiveScriptMessage:(WKScriptMessage *)message
{
	NSDictionary *body = [message.body isKindOfClass:[NSDictionary class]] ? message.body : nil;
	NSString *type = body[@"type"];
	if (![type isKindOfClass:[NSString class]] || !message.frameInfo.isMainFrame) return;
	BOOL fromBridge = [message.world isEqual:FDBridgeWorld()];
	if (!_pageURL || ![message.frameInfo.request.URL isEqual:_pageURL]) return;

	if ([type isEqualToString:@"ready"]) {
		[self.messageDelegate messageWebViewDocumentIsReady:self];
	} else if ([type isEqualToString:@"scroll"]) {
		_scrollY = [body[@"y"] doubleValue];
		_contentHeight = [body[@"height"] doubleValue];
		_viewHeight = [body[@"view"] doubleValue];
		if (![body[@"jumped"] boolValue]) _currentMarkToken = nil;
		NSDictionary *placed = [body[@"marks"] isKindOfClass:[NSDictionary class]] ? body[@"marks"] : nil;
		NSArray *gone = [body[@"gone"] isKindOfClass:[NSArray class]] ? body[@"gone"] : nil;
		NSMutableIndexSet *removed = [NSMutableIndexSet indexSet];
		[_marks enumerateObjectsUsingBlock:^(NSMutableDictionary *mark, NSUInteger index, BOOL *stop) {
			NSNumber *token = mark[@"token"];
			id y = placed[token.stringValue];
			if ([gone containsObject:token]) [removed addIndex:index];
			else if ([y isKindOfClass:[NSNumber class]]) { mark[@"y"] = y; mark[@"placed"] = @YES; }
			else if (![mark[@"placed"] boolValue]) mark[@"y"] = @(self->_contentHeight);
		}];
		if ([body[@"restored"] boolValue]) [self.messageDelegate messageWebViewDidReturnToReadingPosition:self];
		[_marks removeObjectsAtIndexes:removed];
		[self updateMarksView];
	} else if ([type isEqualToString:@"log"]) {
		NSLog(@"%@", body[@"text"]);
	} else if (fromBridge && [type isEqualToString:@"contextmenu"]) {
		NSString *image = body[@"image"];
		_contextImageURL = [image isKindOfClass:[NSString class]] ? [NSURL URLWithString:image] : nil;
	} else if (fromBridge && [type isEqualToString:@"editing"]) {
		_editingTopic = [body[@"editing"] boolValue];
	} else if (fromBridge && [type isEqualToString:@"topic"]) {
		NSString *html = body[@"html"];
		if ([html isKindOfClass:[NSString class]]) [self.messageDelegate messageWebView:self didEditTopic:html];
	}
}

#pragma mark Marks

- (void)addMarkWithIdentifier:(NSString *)identifier color:(NSColor *)color
{
	NSNumber *token = @(++_nextMarkToken);
	NSMutableDictionary *mark = [NSMutableDictionary dictionaryWithObjectsAndKeys:token, @"token", @(_contentHeight), @"y", nil];
	if (identifier) mark[@"identifier"] = identifier;
	if (color) mark[@"color"] = color;
	[_marks addObject:mark];
	[_waitingMarks addObject:token];
	[self updateMarksView];
}

- (NSString *)markCommentsForNextMessage
{
	NSMutableString *comments = [NSMutableString string];
	for (NSNumber *token in _waitingMarks) [comments appendFormat:@"<!--fadim-mark %@-->", token];
	[_placingMarks addObjectsFromArray:_waitingMarks];
	[_waitingMarks removeAllObjects];
	return comments;
}

- (NSString *)scriptForPlacingMarks
{
	if (!_placingMarks.count) return nil;
	NSString *script = [NSString stringWithFormat:@"window.__fadimPlace && __fadimPlace([%@]);", [_placingMarks componentsJoinedByString:@","]];
	[_placingMarks removeAllObjects];
	return script;
}

- (void)removeMarkWithIdentifier:(NSString *)identifier
{
	NSArray *tokens = [[_marks filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"identifier == %@", identifier]] valueForKey:@"token"];
	if (!tokens.count) return;
	[_marks filterUsingPredicate:[NSPredicate predicateWithFormat:@"identifier != %@", identifier]];
	[_waitingMarks removeObjectsInArray:tokens];
	[_placingMarks removeObjectsInArray:tokens];
	[self runScript:[NSString stringWithFormat:@"window.__fadimForget && __fadimForget([%@]);", [tokens componentsJoinedByString:@","]]];
	[self updateMarksView];
}

- (void)removeAllMarks
{
	[_marks removeAllObjects];
	[_waitingMarks removeAllObjects];
	[_placingMarks removeAllObjects];
	_currentMarkToken = nil;
	[self updateMarksView];
}

- (void)updateMarksView
{
	_marksView.marks = _marks;
	_marksView.contentHeight = _contentHeight;
	_marksView.viewHeight = _viewHeight;
	_marksView.needsDisplay = YES;
}

- (CGFloat)lastScrollY { return _scrollY; }
- (CGFloat)lastContentHeight { return _contentHeight; }
- (CGFloat)lastViewHeight { return _viewHeight; }

- (NSArray<NSNumber *> *)markLocations
{
	return [[_marks valueForKey:@"y"] sortedArrayUsingSelector:@selector(compare:)];
}

/// Where the reader is, as JVMarkedScroller measured it: the mark last jumped to, or the scroller's
/// proportion of the whole page.
- (CGFloat)currentPosition
{
	for (NSDictionary *mark in _marks)
		if (_currentMarkToken && [mark[@"token"] isEqual:_currentMarkToken]) return [mark[@"y"] doubleValue];
	CGFloat scrollable = _contentHeight - _viewHeight;
	return scrollable > 0 ? (_scrollY / scrollable) * _contentHeight : 0;
}

- (NSDictionary *)nearestMarkBefore:(BOOL)before
{
	CGFloat position = [self currentPosition];
	NSDictionary *nearest = nil;
	for (NSDictionary *mark in _marks) {
		CGFloat y = [mark[@"y"] doubleValue];
		if (before ? (y < position && (!nearest || y > [nearest[@"y"] doubleValue]))
		           : (y > position && (!nearest || y < [nearest[@"y"] doubleValue])))
			nearest = mark;
	}
	return nearest;
}

- (void)jumpToMark:(NSDictionary *)mark
{
	if (!mark) return;
	_currentMarkToken = mark[@"token"];
	// The mark goes to the middle of the view, as the scroller centered its knob on it.
	[self runScript:[NSString stringWithFormat:@"window.__fadimJumpTo && __fadimJumpTo(%f);", [mark[@"y"] doubleValue] - _viewHeight / 2]];
}

- (BOOL)previousMarkExists { return [self nearestMarkBefore:YES] != nil; }
- (BOOL)nextMarkExists { return [self nearestMarkBefore:NO] != nil; }
- (void)jumpToPreviousMark { [self jumpToMark:[self nearestMarkBefore:YES]]; }
- (void)jumpToNextMark { [self jumpToMark:[self nearestMarkBefore:NO]]; }

- (NSDictionary *)focusMark
{
	for (NSDictionary *mark in _marks) if ([mark[@"identifier"] isEqualToString:@"focus"]) return mark;
	return nil;
}

- (BOOL)focusMarkExists { return [self focusMark] != nil; }
- (void)jumpToFocusMark { [self jumpToMark:[self focusMark]]; }

#pragma mark Keys

- (void)scrollWithCommand:(NSString *)how
{
	[self runScript:[NSString stringWithFormat:@"window.__fadimScroll && __fadimScroll('%@');", how]];
}

- (void)pageUp:(id)sender { [self scrollWithCommand:@"pageUp"]; }
- (void)pageDown:(id)sender { [self scrollWithCommand:@"pageDown"]; }

/// Typing in the transcript goes to the entry field, as it always has; the keys that move through the
/// transcript scroll it, from here or from the entry field.
- (void)keyDown:(NSEvent *)event
{
	if (_editingTopic || !_shouldForwardEvents) {
		[super keyDown:event];
		return;
	}
	NSString *characters = event.charactersIgnoringModifiers;
	unichar key = characters.length ? [characters characterAtIndex:0] : 0;
	NSString *how = nil;
	switch (key) {
		case NSUpArrowFunctionKey: how = @"up"; break;
		case NSDownArrowFunctionKey: how = @"down"; break;
		case NSPageUpFunctionKey: how = @"pageUp"; break;
		case NSPageDownFunctionKey: how = @"pageDown"; break;
		case NSHomeFunctionKey: how = @"top"; break;
		case NSEndFunctionKey: how = @"bottom"; break;
	}
	if (how) [self scrollWithCommand:how];
	else [self forwardSelector:@selector(keyDown:) withObject:event];
}

- (void)paste:(id)sender
{
	if (_editingTopic) [super paste:sender];
	else [self forwardSelector:_cmd withObject:sender];
}

- (void)pasteAsPlainText:(id)sender { [self forwardSelector:_cmd withObject:sender]; }
- (void)pasteAsRichText:(id)sender { [self forwardSelector:_cmd withObject:sender]; }

- (void)forwardSelector:(SEL)selector withObject:(id)object
{
	NSResponder *responder = self.nextResponder;
	while (responder && ([responder isKindOfClass:[NSClipView class]] || [responder isKindOfClass:[NSScrollView class]]))
		responder = responder.nextResponder;
	if (responder) {
		[self.window makeFirstResponder:responder];
		[responder tryToPerform:selector with:object];
	}
}

- (BOOL)resignFirstResponder
{
	BOOL resigned = [super resignFirstResponder];
	// Leaving the view ends a topic edit, as it did in the old view.
	if (resigned && _editingTopic) {
		_editingTopic = NO;
		[self evaluateJavaScript:@"var e = document.getElementById('topicEdit'); if (e) e.blur(); void 0;" inFrame:nil
		          inContentWorld:FDBridgeWorld() completionHandler:nil];
	}
	return resigned;
}

#pragma mark Context menu

static NSSet<NSString *> *FDUnwantedMenuItems(void)
{
	static NSSet *items;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		items = [NSSet setWithArray:@[@"WKMenuItemIdentifierOpenLink", @"WKMenuItemIdentifierOpenLinkInNewWindow",
		                              @"WKMenuItemIdentifierDownloadLinkedFile", @"WKMenuItemIdentifierOpenImageInNewWindow",
		                              @"WKMenuItemIdentifierDownloadImage", @"WKMenuItemIdentifierOpenFrameInNewWindow",
		                              @"WKMenuItemIdentifierOpenMediaInNewWindow", @"WKMenuItemIdentifierDownloadMedia",
		                              @"WKMenuItemIdentifierReload", @"WKMenuItemIdentifierGoBack", @"WKMenuItemIdentifierGoForward",
		                              @"WKMenuItemIdentifierInspectElement"]];
	});
	return items;
}

- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event
{
	[super willOpenMenu:menu withEvent:event];

	NSArray<NSMenuItem *> *ours = [self.messageDelegate messageWebView:self menuItemsForImageURL:_contextImageURL];
	_contextImageURL = nil;
	if (!ours) {
		[menu removeAllItems];
		return;
	}

	for (NSMenuItem *item in [menu.itemArray copy])
		if (item.identifier && [FDUnwantedMenuItems() containsObject:item.identifier]) [menu removeItem:item];
	// Drop separators left at the ends or side by side.
	for (NSMenuItem *item in [menu.itemArray copy]) {
		NSInteger index = [menu indexOfItem:item];
		if (item.isSeparatorItem && (index == 0 || index == menu.numberOfItems - 1 || [menu itemAtIndex:index - 1].isSeparatorItem))
			[menu removeItem:item];
	}
	if (menu.numberOfItems && ours.count) [menu addItem:[NSMenuItem separatorItem]];
	for (NSMenuItem *item in ours) [menu addItem:item];
}

#pragma mark Drops

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender
{
	id<FDMessageWebViewDelegate> delegate = self.messageDelegate;
	return (_allowsDragAndDrop && [delegate respondsToSelector:_cmd]) ? [delegate draggingEntered:sender] : NSDragOperationNone;
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender
{
	id<FDMessageWebViewDelegate> delegate = self.messageDelegate;
	return (_allowsDragAndDrop && [delegate respondsToSelector:_cmd]) ? [delegate draggingUpdated:sender] : NSDragOperationNone;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender
{
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender
{
	id<FDMessageWebViewDelegate> delegate = self.messageDelegate;
	return _allowsDragAndDrop && [delegate respondsToSelector:_cmd] && [delegate prepareForDragOperation:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
	id<FDMessageWebViewDelegate> delegate = self.messageDelegate;
	return _allowsDragAndDrop && [delegate respondsToSelector:_cmd] && [delegate performDragOperation:sender];
}

- (void)concludeDragOperation:(id<NSDraggingInfo>)sender
{
	id<FDMessageWebViewDelegate> delegate = self.messageDelegate;
	if (_allowsDragAndDrop && [delegate respondsToSelector:_cmd]) [delegate concludeDragOperation:sender];
}

#pragma mark Navigation

- (BOOL)isMessagePage:(NSURL *)url
{
	return [FDPathForMessageViewURL(url) hasPrefix:@"/.fadim-page/"];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler
{
	NSURL *url = action.request.URL;
	if (action.navigationType == WKNavigationTypeOther && action.targetFrame.isMainFrame && [self isMessagePage:url]) {
		decisionHandler(WKNavigationActionPolicyAllow);
		return;
	}
	decisionHandler(WKNavigationActionPolicyCancel);

	// Only a link the user clicked leaves the view; scripts cannot open anything.
	if (action.navigationType != WKNavigationTypeLinkActivated || !url) return;
	NSString *scheme = url.scheme.lowercaseString;
	if ([scheme isEqualToString:@"irc"] || [scheme isEqualToString:@"ircs"]) {
		// IRC links in a chat belong to Fadim, even when another app is the system's IRC handler.
		[[NSNotificationCenter defaultCenter] postNotificationName:@"AIURLHandleNotification" object:url.absoluteString];
	} else if (!url.isFileURL && ![scheme isEqualToString:FDMessageViewURLScheme]) {
		NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
		configuration.activates = !(action.modifierFlags & NSEventModifierFlagCommand);
		[[NSWorkspace sharedWorkspace] openURL:url configuration:configuration completionHandler:nil];
	}
}

- (WKNavigation *)loadRequest:(NSURLRequest *)request
{
	_pageURL = request.URL;
	_pageNavigation = [super loadRequest:request];
	return _pageNavigation;
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation
{
	if (navigation != _pageNavigation) return;
	[self.messageDelegate messageWebViewDidFinishLoading:self];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView
{
	NSLog(@"Message view: the web content process ended; reloading the view");
	_pageNavigation = nil;
	_pageURL = nil;
	[self removeAllMarks];
	[self.messageDelegate messageWebViewContentProcessDidTerminate:self];
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
   forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features
{
	return nil;
}

@end
