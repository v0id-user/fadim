/*
 * FDUIProbe: a test-only library injected into Fadim.app with DYLD_INSERT_LIBRARIES.
 *
 * It runs a small script against the live app and writes what it sees to a folder,
 * so UI checks need no Screen Recording or Accessibility permission: the app renders
 * its own windows into PNG files.
 *
 *   FADIM_PROBE_SCRIPT  path of the script (one command per line, # for comments)
 *   FADIM_PROBE_OUT     folder for snapshots and the report
 *
 * Commands:
 *   wait <seconds>            let the run loop spin
 *   snapshot <name>           every visible window → <name>-<n>.png
 *   menu <A>/<B>/<C>          perform the menu item found by its titles
 *   expect-window <title>     fail unless a visible window has this title
 *   quit                      terminate the app; the exit status is 0 only if nothing failed
 *
 * IRC commands (they drive the app's own objects, as a user's clicks would reach them):
 *   debug-log                         write Fadim's debug log under the test home's Library/Logs
 *   irc-account <nick> <host> <port>  create an IRC account, enabled by irc-connect, for the commands below
 *   irc-use <nick>                    use the account for that nick (made in this run, or kept from the last)
 *   client-certificate <p12> <password>
 *                                     load a test identity from a PKCS#12 file into memory and add it to the
 *                                     certificates Fadim lists, so the user's keychain is never touched
 *   edit-account                      open the account's editor, as Edit in the Accounts preferences does
 *   select-tab <label>                show the tab with that label in a visible window or sheet
 *   type-account-field <outlet> <text>  type the text, "\n" for Return, into a field of the account editor
 *                                     that edit-account opened, replacing what it held (the outlet names the field)
 *   choose-popup <item>               choose the item with that title in the visible pop-up menu that has it
 *   expect-popup <item>               fail unless a visible pop-up menu shows that item as its choice
 *   click-button <title>              press the visible button with that title
 *   time-zone <minutes east of UTC>   change the test process's default time zone only
 *   simulate-sleep / simulate-wake    post the notifications Fadim gets when the Mac goes to sleep and wakes
 *                                     (simulated: the Mac does not sleep)
 *   simulate-unreachable <host> / simulate-reachable <host>
 *                                     tell the accounts the system's reachability check says the host went or
 *                                     came back (simulated: the network does not change)
 *   simulate-path-lost / simulate-path-back
 *                                     tell the account's connection its network path became unusable or usable,
 *                                     as Network.framework does on a Wi-Fi or VPN change (simulated)
 *   irc-pref <key>=<value>            set an account preference; "@int:5", "@bool:1" or a string
 *   irc-password <password>           give the account a password for this run only; the probe keeps Fadim
 *                                     away from every keychain, so nothing is looked up or saved there
 *   irc-connect / irc-disconnect      bring the account online or offline
 *   irc-expect-enabled <1|0>          fail unless the account is enabled, or is disabled and offline
 *   wait-online <s> / wait-offline <s>
 *   irc-join <#channel>               open the channel the way Join Chat does
 *   irc-query <nick>                  open a private chat
 *   irc-type <chat> <text>            type into the chat's message field and press Return
 *   type-tab <chat> <text>            type into the chat's message field and press Tab, as for completing a nick
 *   expect-entry <chat> <text>        fail unless the chat's message field holds exactly the text; put it in
 *                                     double quotes to keep spaces at its ends
 *   expect-contact <nick> <online|offline>  fail unless the account's contact for the nick is in that state
 *   wait-contact <s> <nick> <online|offline>  wait until it is
 *   add-contact <nick>                add the nick to the contact list's Contacts group, as Add Contact does
 *   add-bookmark <chat> <autojoin|manual>  bookmark the chat, as Add Bookmark does, and set Automatically Join
 *                                     as the bookmark's inspector does
 *   wait-table-text <s> <text>        wait until a table in a visible window has a cell with exactly that text
 *   choose-table-row <text>           select the row with that cell in a visible window's table, as a click does
 *   fill-password-prompt <s> <password>  wait for a password prompt, type the password, leave "save" off and
 *                                     press OK
 *   select <chat>                     show the chat's tab and wait until its view is on screen at its size
 *                                     (it becomes active only if its window is main)
 *   activate <chat>                   show the chat and make it the active chat, as its window does when it is
 *                                     the main window; the test app runs behind the user's apps, so its window
 *                                     is not main and select alone leaves the chat inactive
 *   wait-text <chat> <s> <text>       wait until the message view shows the text
 *   expect-no-text <chat> <text>      fail if the message view shows the text
 *   expect-count <chat> <n> <text>    fail unless the text appears exactly n times
 *   wait-participant <chat> <s> <nick>, expect-no-participant <chat> <nick>
 *   wait-members <chat> <s> <n>       wait until the chat and its member list show n members, and report how long
 *                                     that took
 *   scroll-members <chat>             scroll the member list from top to bottom and report how long each step took
 *   expect-topic <chat> <text>        fail unless the chat's topic contains the text
 *   expect-unread <chat> <n>          fail unless the chat has n unviewed messages
 *   wait-tab-count <s> <chat> <n> <grey|red>
 *                                     wait until the chat's tab draws n unread messages in that color and is just as wide
 *                                     as its name and count need; 0 none: until it draws no count
 *   expect-flag <chat> <nick> <op|voice|none>
 *   save-text <chat> <file>           write the message view's text to the out folder
 *   stats <label>                     report memory footprint and CPU time used so far, and the
 *                                     footprint of the WebContent processes behind open web views
 *   startup                           report the seconds from process start to Fadim's "finished loading"
 *   block-main <s>                    keep the main thread busy for that long, as a slow machine would
 *   reset-events
 *   expect-events <eventID> <n>       fail unless the event was generated n times
 *   scroll <chat> <top|bottom|up N>   scroll the message view
 *   expect-at-bottom <chat> / expect-not-at-bottom <chat>
 *   js <chat> <expression>            report the value of a JavaScript expression in the message view
 *   wait-js <chat> <s> <expression>   wait until the JavaScript expression is true in the message view
 *   expect-previous-mark <chat>       fail unless a mark lies above the visible part of the view
 *   jump-previous-mark <chat>         scroll to the previous mark, as Previous Mark in the menu does
 *   user-edit-topic <chat> <text>     double-click the topic, type the text and press Return, as a user
 *   expect-js <chat> <expression>     fail unless the JavaScript expression is true in the message view
 *   expect-view-fills <chat>          fail unless the chat's message view reaches the top of its tab
 *   resize-window <chat> <w> <h>      resize the chat's window, as dragging its corner does
 *   raise <chat> / lower <chat>       float the chat's window above other apps' windows, or put it back
 *   window-state <chat>               report whether the chat's window can be seen
 *   keep-view <chat>                  remember the message view's text, marks and scroll position
 *   kill-web <chat>                   end the message view's WebContent process, as a crash or the system would
 *   expect-view-kept <chat> <s>       wait until the message view shows the kept text, marks and scroll
 *                                     position again (within 2 points)
 *   expect-notification <s> <text>    wait for a notification whose title or body contains the text
 *   save-menus <file>                 write the menu bar's menus, items and submenus to <out>/<file>; items
 *                                     AppKit keeps hidden (shortcut holders) and alternates are marked
 *   check-menus                       fail if a menu shows two items that look and act the same (title, action,
 *                                     target, tag and represented object), or has an item that can never do
 *                                     anything: it has no action, or one no class implements
 *   applescript <source>              run AppleScript inside Fadim and report its result; "$app" stands for
 *                                     Fadim's bundle identifier
 *   get-info <chat>                   open the Get Info window for the chat's contact
 *   expect-control-text <title> | <text>  fail unless a label or button in that window shows the text
 *   expect-no-control-text <title> | <text>  fail if a visible label or button in that window shows the text
 *   prefs <pane>                      open Preferences at a pane ("General", "Accounts", ...)
 *   app-pref <group> <key>=<value>    set an application preference, as irc-pref does for the account;
 *   app-pref <group> | <key>=<value>  the same, for a group whose name has spaces
 *   old-log <chat> <days>             write a chat log last changed that many days ago
 *   expect-log <chat> / wait-log-gone <s> <chat>
 *   log-search <s> <file> <text>      type the text into the open transcript viewer's search field, wait until
 *                                     its search and any indexing are done, and write each result row ("To |
 *                                     From | Date") to <out>/<file>; the report gives the count and the seconds
 *   log-type-search <s> <file> <text> the same, typing the text one letter at a time, the field starting a
 *                                     search after each letter as it does for a fast typist
 *   log-open <s> <text>               select the result row with the text in a cell, as a click does, and
 *                                     wait until the transcript shows
 *   expect-log-content <text>         fail unless the shown transcript contains the text
 *   wait-icon <s> <what> <max> <png>  wait until an icon looks like the picture: its mean difference per channel
 *                                     (0-255, drawn at 64 pixels) is at most max. <what> is app (NSApp's icon,
 *                                     which alerts show), dock (the Dock tile), finder (the icon Finder shows for
 *                                     the running bundle), about (the About box's picture) or generic (the
 *                                     icon macOS gives an application that has none)
 *   wait-icon-unlike <s> <what> <min> <png>   the same, until it differs by at least min
 *                                     Instead of a PNG, @<name> compares with an icon kept by keep-icon.
 *                                     <what>:center compares the middle half of both, where macOS 26 draws
 *                                     an icon inside the plate it gives it
 *   keep-icon <name> <what>           keep the icon as it is now, for wait-icon's @<name>
 *   save-icon <what> <file>           write that icon to <out>/<file> as a 256-pixel PNG
 *   expect-no-notification <text>     fail if any notification so far contains the text
 *   wait-chat <s> <name>              wait until a chat with this name is open
 *   close-chat <chat>                 close the chat, as its tab's close button does
 *   open-url <url>                    hand the app a URL, as opening a link in another app does
 *   expect-alert <s> <text>           wait for a modal alert whose message contains the text
 *   expect-no-alert <text>            fail if any window on screen shows the text
 *   alert-button <title>              press a button of the open modal alert
 *   deactivate                        put Fadim behind other apps, and wait until it is
 *   simulate-foreground               report an active app to the notification action for the rest of this launch,
 *                                     and keep the active chat when the system's focus goes elsewhere
 *   signal <name>                     create <out>/signal-<name> for the test driver
 *   wait-file <s> <name>              wait for the test driver to create <out>/go-<name>
 *
 * This file is never linked into Fadim.app.
 */

#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <Security/Security.h>
#import <UserNotifications/UserNotifications.h>
#import <WebKit/WebKit.h>
#import <dlfcn.h>
#import <libproc.h>
#import <mach/mach.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <sys/resource.h>
#import <sys/sysctl.h>

/// The part of the tab bar's cell that says where the unread count is drawn.
@protocol FDTabCell
- (NSRect)objectCounterRectForBounds:(NSRect)bounds;
@end

/// The Adium objects the probe talks to, declared here so the probe needs none of their headers.
@interface NSObject (FDProbeAdium)
- (void)handleURLEvent:(NSAppleEventDescriptor *)event withReplyEvent:(NSAppleEventDescriptor *)replyEvent;
- (id)accountController;
- (id)componentLoader;
- (id)preferenceForKey:(NSString *)key group:(NSString *)group;
- (NSArray *)accounts;
- (id)initWithIdentity:(SecIdentityRef)identity;
- (id)pluginWithClassName:(NSString *)className;
+ (id)defaultMonitor;
- (id)chatController;
- (id)interfaceController;
- (id)contactAlertsController;
- (id)firstServiceWithServiceID:(NSString *)serviceID;
- (id)createAccountWithService:(id)service UID:(NSString *)uid;
- (void)addAccount:(id)account;
- (void)setPreference:(id)value forKey:(NSString *)key group:(NSString *)group;
- (void)setPasswordTemporarily:(NSString *)password;
- (void)setShouldBeOnline:(BOOL)online;
- (BOOL)online;
- (id)chatWithName:(NSString *)name identifier:(id)identifier onAccount:(id)account chatCreationInfo:(NSDictionary *)info;
- (id)chatWithContact:(id)contact;
- (id)contactWithUID:(NSString *)uid;
- (NSSet *)openChats;
- (id)chatContainer;
- (id)messageViewController;
- (id)messageDisplayController;
- (id)messageView;
- (void)jumpToPreviousMark;
- (NSTextView *)textEntryView;
- (void)sendMessage:(id)sender;
- (void)setActiveChat:(id)chat;
- (void)chatDidBecomeActive:(id)chat;
- (CGFloat)lastScrollY;
- (id)contactController;
- (id)groupWithUID:(NSString *)uid;
- (id)bookmarkForChat:(id)chat inGroup:(id)group;
- (void)addContact:(id)contact toGroup:(id)group;
- (id)openChat:(id)chat;
- (NSArray *)containedObjects;
- (NSString *)UID;
- (id)valueForProperty:(NSString *)key;
- (void)setEnabled:(BOOL)enabled;
- (BOOL)enabled;
- (id)preferenceController;
- (void)controllerWillClose;
- (void)openPreferencesToCategoryWithIdentifier:(NSString *)identifier;
+ (NSString *)logBasePath;
- (NSUInteger)unviewedContentCount;
- (NSInteger)flagsForContact:(id)contact;
- (id)account;
- (id)listObject;
- (BOOL)isGroupChat;
- (NSString *)stringByEvaluatingJavaScriptFromString:(NSString *)script;
@end

static CFAbsoluteTime gLoadedAfter;
static NSString *gOut;
static NSMutableArray<NSString *> *gLines;
static NSUInteger gFailures;
/// Notifications the app delivered, as "title\nbody". The probe records them in place of showing
/// them, so a test run never asks for notification permission or puts banners on the screen.
static NSMutableArray<NSString *> *gNotifications;

static void FDReport(NSString *line)
{
	NSString *path = [gOut stringByAppendingPathComponent:@"report.txt"];
	NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
	if (!fh) {
		[[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
		fh = [NSFileHandle fileHandleForWritingAtPath:path];
	}
	[fh seekToEndOfFile];
	[fh writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
	[fh closeFile];
}

static void FDFail(NSString *line)
{
	gFailures++;
	FDReport([@"FAIL " stringByAppendingString:line]);
}

static NSArray<NSWindow *> *FDVisibleWindows(void)
{
	NSMutableArray *windows = [NSMutableArray array];
	for (NSWindow *window in [NSApp orderedWindows]) {
		if (window.isVisible && window.frame.size.width > 1 && window.frame.size.height > 1)
			[windows addObject:window];
	}
	return windows;
}

/// Writes a menu's items, one per line, indented by depth, with their submenus.
static void FDDescribeMenu(NSMenu *menu, NSUInteger depth, NSMutableString *text)
{
	[menu update];
	NSString *indent = [@"" stringByPaddingToLength:depth * 2 withString:@" " startingAtIndex:0];
	for (NSMenuItem *item in menu.itemArray) {
		NSString *title = item.isSeparatorItem ? @"---" : item.title;
		if (item.isHidden) title = [title stringByAppendingString:@" (hidden)"];
		if (item.isAlternate) title = [title stringByAppendingString:@" (alternate)"];
		[text appendFormat:@"%@%@\n", indent, title];
		if (item.submenu) FDDescribeMenu(item.submenu, depth + 1, text);
	}
}

/// Whether any class in the process has an instance method for the selector.
static BOOL FDAnyClassImplements(SEL selector)
{
	static NSMutableDictionary<NSString *, NSNumber *> *known;
	if (!known) known = [NSMutableDictionary dictionary];
	NSString *name = NSStringFromSelector(selector);
	NSNumber *answer = known[name];
	if (answer) return answer.boolValue;
	unsigned int count = 0;
	Class *classes = objc_copyClassList(&count);
	BOOL found = NO;
	for (unsigned int i = 0; i < count && !found; i++) {
		unsigned int methodCount = 0;
		Method *methods = class_copyMethodList(classes[i], &methodCount);
		for (unsigned int m = 0; m < methodCount && !found; m++) found = method_getName(methods[m]) == selector;
		free(methods);
	}
	free(classes);
	known[name] = @(found);
	return found;
}

/// Problems with a menu and its submenus: two shown items that look and act the same, and items no one can
/// act on. Items may share a title when they do different things, as Status's two Custom… items do.
static void FDCheckMenu(NSMenu *menu, NSString *path, NSMutableArray<NSString *> *problems)
{
	[menu update];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	for (NSMenuItem *item in menu.itemArray) {
		if (item.isSeparatorItem || item.isHidden) continue;
		NSString *itemPath = [path stringByAppendingFormat:@"/%@", item.title];
		// An alternate replaces the item before it while a modifier is held; the two share a place.
		if (!item.isAlternate) {
			NSString *key = [NSString stringWithFormat:@"%@|%@|%p|%ld|%@", item.title, NSStringFromSelector(item.action),
			                 item.target, (long)item.tag, item.representedObject];
			if ([seen containsObject:key]) [problems addObject:[@"shown twice: " stringByAppendingString:itemPath]];
			[seen addObject:key];
		}
		if (item.submenu) {
			// macOS fills the Services menu itself, at times with a disabled "No Services Apply" placeholder
			// whose private action no class implements.
			if (item.submenu != NSApp.servicesMenu) FDCheckMenu(item.submenu, itemPath, problems);
		} else if (item.action) {
			BOOL acts = item.target ? [item.target respondsToSelector:item.action] : FDAnyClassImplements(item.action);
			if (!acts) [problems addObject:[NSString stringWithFormat:@"nothing implements %@: %@", NSStringFromSelector(item.action), itemPath]];
		} else {
			// AppKit leaves an item without an action when the nib names one its target does not have. A heading
			// has none either: its items are indented below it, or it is one of macOS's section headers, as in the
			// Move & Resize menu it adds to Window.
			NSInteger next = [menu indexOfItem:item] + 1;
			BOOL heading = next < menu.numberOfItems && [menu itemAtIndex:next].indentationLevel > item.indentationLevel;
			if (@available(macOS 14.0, *)) heading = heading || item.isSectionHeader;
			if (!heading) [problems addObject:[@"does nothing: " stringByAppendingString:itemPath]];
		}
	}
}

static NSMenuItem *FDMenuItem(NSString *path)
{
	NSMenu *menu = [NSApp mainMenu];
	NSMenuItem *item = nil;
	NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
	// A title can hold a slash itself ("Show Join/Leave Messages"): each level takes the fewest parts that
	// name one of its items.
	for (NSUInteger first = 0; first < parts.count; ) {
		if (!menu) return nil;
		[menu update];
		item = nil;
		NSUInteger last = first;
		for (; last < parts.count && !item; last++) {
			NSString *title = [[parts subarrayWithRange:NSMakeRange(first, last - first + 1)] componentsJoinedByString:@"/"];
			for (NSMenuItem *candidate in menu.itemArray) {
				if ([candidate.title isEqualToString:title]) { item = candidate; break; }
			}
		}
		if (!item) return nil;
		menu = item.submenu;
		first = last;
	}
	return item;
}

/// Spin the run loop until a block reports it is done, for WebKit calls that answer later.
static void FDWait(NSTimeInterval timeout, BOOL (^done)(void))
{
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (!done() && [deadline timeIntervalSinceNow] > 0)
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}

/// The WebContent processes that draw the web views under a view.
static void FDCollectWebProcesses(NSView *view, NSMutableSet *pids)
{
	if ([view isKindOfClass:[WKWebView class]] && [view respondsToSelector:@selector(_webProcessIdentifier)]) {
		pid_t pid = ((pid_t (*)(id, SEL))objc_msgSend)(view, @selector(_webProcessIdentifier));
		if (pid > 0) [pids addObject:@(pid)];
	}
	for (NSView *subview in view.subviews) FDCollectWebProcesses(subview, pids);
}

/// A web view draws in another process, so a window's cached drawing leaves it blank: draw WebKit's own
/// snapshot of each web view over its place in the window's image.
static void FDDrawWebViews(NSView *view, NSView *root, NSBitmapImageRep *rep)
{
	for (NSView *subview in view.subviews) {
		if (![subview isKindOfClass:[WKWebView class]]) {
			FDDrawWebViews(subview, root, rep);
			continue;
		}
		if (subview.isHiddenOrHasHiddenAncestor) continue;
		__block NSImage *image = nil;
		__block BOOL finished = NO;
		[(WKWebView *)subview takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *snapshot, NSError *error) {
			image = snapshot;
			finished = YES;
		}];
		FDWait(5, ^BOOL{ return finished; });
		if (!image) continue;
		NSRect rect = [root convertRect:subview.bounds fromView:subview];
		if (root.isFlipped) rect.origin.y = NSHeight(root.bounds) - NSMaxY(rect);
		[NSGraphicsContext saveGraphicsState];
		NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
		NSRect visible = [root convertRect:subview.visibleRect fromView:subview];
		if (root.isFlipped) visible.origin.y = NSHeight(root.bounds) - NSMaxY(visible);
		NSRectClip(visible);
		[image drawInRect:rect];
		[NSGraphicsContext restoreGraphicsState];
	}
}

static void FDSnapshot(NSString *name)
{
	NSUInteger index = 0;
	for (NSWindow *window in FDVisibleWindows()) {
		NSView *view = window.contentView.superview ?: window.contentView;
		NSRect bounds = view.bounds;
		NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:bounds];
		if (!rep) continue;
		[view cacheDisplayInRect:bounds toBitmapImageRep:rep];
		FDDrawWebViews(view, view, rep);
		NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
		NSString *file = [NSString stringWithFormat:@"%@-%lu.png", name, (unsigned long)index++];
		[png writeToFile:[gOut stringByAppendingPathComponent:file] atomically:YES];
		FDReport([NSString stringWithFormat:@"snapshot %@ \"%@\" %@", file, window.title, NSStringFromRect(window.frame)]);
	}
}


static id gAccount;
static NSMutableDictionary<NSString *, id> *gAccounts;
static NSString *gKeptText;
static NSArray<NSNumber *> *gKeptMarks;
static double gKeptScrollY;
static BOOL gKeptAtBottom;
static NSUInteger gKeptCount;
static NSCountedSet<NSString *> *gEvents;
static id (*gOriginalGenerateEvent)(id, SEL, NSString *, id, id, NSSet *);

static id FDAdium(void)
{
	id __unsafe_unretained *slot = (id __unsafe_unretained *)dlsym(RTLD_DEFAULT, "adium");
	return slot ? *slot : nil;
}

static id FDProbeGenerateEvent(id self, SEL _cmd, NSString *eventID, id listObject, id userInfo, NSSet *performed)
{
	if (eventID) [gEvents addObject:eventID];
	return gOriginalGenerateEvent(self, _cmd, eventID, listObject, userInfo, performed);
}

static void FDCountEvents(void)
{
	if (gEvents) return;
	gEvents = [NSCountedSet set];
	Class cls = [[FDAdium() contactAlertsController] class];
	Method method = class_getInstanceMethod(cls, @selector(generateEvent:forListObject:userInfo:previouslyPerformedActionIDs:));
	if (method) gOriginalGenerateEvent = (void *)method_setImplementation(method, (IMP)FDProbeGenerateEvent);
}

/// An open chat by channel name, nick or display name.
static BOOL FDViewShowsText(NSView *view, NSString *text)
{
	if (view.hidden) return NO;
	NSString *shown = nil;
	if ([view isKindOfClass:[NSTextField class]]) shown = ((NSTextField *)view).stringValue;
	else if ([view isKindOfClass:[NSButton class]]) shown = ((NSButton *)view).title;
	else if ([view isKindOfClass:[NSTextView class]]) shown = ((NSTextView *)view).string;
	if (shown && [shown rangeOfString:text].location != NSNotFound) return YES;
	for (NSView *subview in view.subviews) {
		if (FDViewShowsText(subview, text)) return YES;
	}
	return NO;
}

static id FDChat(NSString *name)
{
	for (id chat in [[FDAdium() chatController] openChats]) {
		NSArray *names = @[[chat valueForKey:@"name"] ?: @"", [chat valueForKey:@"displayName"] ?: @"", [[chat listObject] UID] ?: @""];
		for (NSString *candidate in names) {
			if ([candidate caseInsensitiveCompare:name] == NSOrderedSame) return chat;
		}
	}
	return nil;
}

/// Like FDWait, but also hands queued events (posted clicks and keys) to the app.
static void FDWaitWithEvents(NSTimeInterval timeout, BOOL (^done)(void))
{
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (!done() && [deadline timeIntervalSinceNow] > 0) {
		NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]
		                                       inMode:NSDefaultRunLoopMode dequeue:YES];
		if (event) [NSApp sendEvent:event];
	}
}

/// A BOOL instance variable, read through the runtime: WKWebView refuses key-value access to them.
static BOOL FDBoolIvar(id object, const char *name)
{
	Ivar ivar = class_getInstanceVariable([object class], name);
	return ivar ? *(BOOL *)((char *)(__bridge void *)object + ivar_getOffset(ivar)) : NO;
}

static id FDWebView(id chat)
{
	return [[[[chat chatContainer] messageViewController] messageDisplayController] messageView];
}

/// Run a script in a chat's message view and wait for its result, as text ("" for no text).
static NSString *FDJS(id chat, NSString *script)
{
	WKWebView *webView = FDWebView(chat);
	if (![webView isKindOfClass:[WKWebView class]]) return nil;
	__block NSString *value = nil;
	__block BOOL finished = NO;
	[webView evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
		if ([result isKindOfClass:[NSString class]]) value = result;
		else if ([result isKindOfClass:[NSNumber class]]) value = [result stringValue];
		else value = @"";
		finished = YES;
	}];
	FDWait(10, ^BOOL{ return finished; });
	return value;
}

static NSString *FDChatText(id chat)
{
	// Message styles keep runs of spaces with no-break spaces; tests match ordinary ones.
	NSString *text = FDJS(chat, @"document.body ? document.body.innerText : ''") ?: @"";
	return [text stringByReplacingOccurrencesOfString:@"\u00a0" withString:@" "];
}

/// The chat's text as a reader compares it: a line of nothing but spaces counts as empty. A style's fade
/// that has not finished (Renkoo's, whose timers a hidden test window slows) puts a space on the empty line
/// between two groups in innerText; nothing shows there.
static NSString *FDViewText(id chat)
{
	static NSRegularExpression *blank;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ blank = [NSRegularExpression regularExpressionWithPattern:@"^[ \t]+$" options:NSRegularExpressionAnchorsMatchLines error:NULL]; });
	NSString *text = FDChatText(chat);
	return [blank stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@""];
}

/// Where the chat's marks are now: the page reports them again first, as it does when its layout changes
/// in a window that draws.
static NSArray<NSNumber *> *FDMarks(id chat)
{
	FDJS(chat, @"window.__fadimReport && __fadimReport(), ''");
	return [FDWebView(chat) valueForKey:@"markLocations"];
}

static NSUInteger FDCount(NSString *text, NSString *needle)
{
	NSUInteger count = 0;
	NSRange range = NSMakeRange(0, text.length);
	while (needle.length) {
		NSRange found = [text rangeOfString:needle options:0 range:range];
		if (found.location == NSNotFound) break;
		count++;
		range = NSMakeRange(NSMaxRange(found), text.length - NSMaxRange(found));
	}
	return count;
}

static BOOL FDHasParticipant(id chat, NSString *nick)
{
	for (id contact in [chat containedObjects]) {
		if ([[contact UID] caseInsensitiveCompare:nick] == NSOrderedSame) return YES;
	}
	return NO;
}

/// The chat's member list, as its window shows it.
static NSOutlineView *FDMemberList(id chat)
{
	id controller = [[chat chatContainer] messageViewController];
	@try {
		return [controller valueForKey:@"userListView"];
	} @catch (NSException *exception) {
		return nil;
	}
}

/// A sorted list of numbers as "median=… p95=… max=…", with the count.
static NSString *FDSpread(NSArray<NSNumber *> *values, NSString *unit)
{
	if (!values.count) return @"count=0";
	NSArray<NSNumber *> *sorted = [values sortedArrayUsingSelector:@selector(compare:)];
	double (^at)(double) = ^double(double share) { return sorted[MIN(sorted.count - 1, (NSUInteger)(share * sorted.count))].doubleValue; };
	return [NSString stringWithFormat:@"count=%lu median=%.2f%@ p95=%.2f%@ max=%.2f%@", (unsigned long)sorted.count,
	        at(0.5), unit, at(0.95), unit, sorted.lastObject.doubleValue, unit];
}

static id FDParticipant(id chat, NSString *nick)
{
	for (id contact in [chat containedObjects]) {
		if ([[contact UID] caseInsensitiveCompare:nick] == NSOrderedSame) return contact;
	}
	return nil;
}

/// Split "a b rest of line" into count words and the rest.
static NSArray<NSString *> *FDWords(NSString *argument, NSUInteger count)
{
	NSMutableArray *words = [NSMutableArray array];
	NSString *rest = argument;
	for (NSUInteger index = 0; index < count; index++) {
		NSRange space = [rest rangeOfString:@" "];
		if (space.location == NSNotFound) { [words addObject:rest]; rest = @""; continue; }
		[words addObject:[rest substringToIndex:space.location]];
		rest = [rest substringFromIndex:space.location + 1];
	}
	[words addObject:rest];
	return words;
}

static id FDPrefValue(NSString *value)
{
	if ([value hasPrefix:@"@int:"]) return @([[value substringFromIndex:5] integerValue]);
	if ([value hasPrefix:@"@bool:"]) return @([[value substringFromIndex:6] boolValue]);
	if ([value hasPrefix:@"@list:"]) return [[value substringFromIndex:6] componentsSeparatedByString:@","];
	return value;
}

/// The open transcript viewer's window controller.
static NSWindowController *FDLogViewer(void)
{
	for (NSWindow *window in NSApp.windows) {
		if (window.isVisible && [window.windowController isKindOfClass:objc_getClass("AILogViewerWindowController")]) return window.windowController;
	}
	return nil;
}

static NSWindow *FDAlertWindow(void)
{
	NSWindow *modal = [NSApp modalWindow];
	if (modal) return modal;
	for (NSWindow *window in [NSApp windows]) {
		if (window.isVisible && [NSStringFromClass(window.class) containsString:@"Alert"]) return window;
	}
	return nil;
}

static NSString *FDWindowText(NSView *view)
{
	NSMutableString *text = [NSMutableString string];
	if ([view isKindOfClass:[NSTextField class]]) [text appendFormat:@"%@\n", [(NSTextField *)view stringValue]];
	for (NSView *subview in view.subviews) [text appendString:FDWindowText(subview)];
	return text;
}

static void FDCollectViews(NSView *view, Class kind, NSMutableArray *found)
{
	if ([view isKindOfClass:kind] && !view.isHiddenOrHasHiddenAncestor) [found addObject:view];
	for (NSView *subview in view.subviews) FDCollectViews(subview, kind, found);
}

static NSArray *FDVisibleViews(Class kind)
{
	NSMutableArray *found = [NSMutableArray array];
	for (NSWindow *window in FDVisibleWindows()) FDCollectViews(window.contentView, kind, found);
	return found;
}

/// What the chat's tab draws as its unread count, as wait-tab-count names it.
static NSString *FDTabCount(id chat)
{
	Class kind = NSClassFromString(@"MMAttachedTabBarButton");
	for (NSButton *tab in kind ? FDVisibleViews(kind) : @[]) {
		id item = [tab valueForKey:@"tabViewItem"];
		if (!chat || ![item respondsToSelector:@selector(chat)] || [item valueForKey:@"chat"] != chat) continue;
		id cell = tab.cell;
		// Narrower cuts the name short; wider means it kept room for a count that has gone.
		CGFloat needed = [[tab valueForKey:@"desiredWidth"] doubleValue];
		if (fabs(NSWidth(tab.frame) - needed) > 1)
			return [NSString stringWithFormat:@"a tab %.0f wide that needs %.0f", NSWidth(tab.frame), needed];
		if (NSWidth([(id<FDTabCell>)cell objectCounterRectForBounds:tab.bounds]) < 1) return @"0 none";
		NSColor *color = [[tab valueForKey:@"objectCountColor"] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
		return [NSString stringWithFormat:@"%@ %@", [[cell valueForKey:@"attributedObjectCountStringValue"] string],
		        color.redComponent > color.greenComponent + 0.2 ? @"red" : @"grey"];
	}
	return @"no tab";
}

/// The icon one part of Fadim shows, as wait-icon names it.
static NSImage *FDIcon(NSString *what)
{
	if ([what isEqualToString:@"app"]) return NSApp.applicationIconImage;
	if ([what isEqualToString:@"dock"]) {
		NSView *tile = NSApp.dockTile.contentView;
		return [tile isKindOfClass:[NSImageView class]] ? ((NSImageView *)tile).image : nil;
	}
	if ([what isEqualToString:@"finder"]) return [[NSWorkspace sharedWorkspace] iconForFile:NSBundle.mainBundle.bundlePath];
	if ([what isEqualToString:@"generic"]) return [[NSWorkspace sharedWorkspace] iconForContentType:UTTypeApplicationBundle];
	if ([what isEqualToString:@"about"]) {
		for (NSWindow *window in FDVisibleWindows()) {
			if (![window.windowController isKindOfClass:objc_getClass("LNAboutBoxController")]) continue;
			NSMutableArray *buttons = [NSMutableArray array];
			FDCollectViews(window.contentView, [NSButton class], buttons);
			for (NSButton *button in buttons) {
				if (button.image.size.width >= 100) return button.image;
			}
		}
	}
	return nil;
}

/// Icons kept by keep-icon, by name.
static NSMutableDictionary<NSString *, NSImage *> *gKeptIcons;

/// The image drawn into a square bitmap of the given side, over transparency.
static NSBitmapImageRep *FDIconBitmap(NSImage *image, NSInteger side, BOOL center)
{
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side bitsPerSample:8
	                                                           samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
	                                                               bytesPerRow:side * 4 bitsPerPixel:32];
	memset(rep.bitmapData, 0, side * side * 4);
	[NSGraphicsContext saveGraphicsState];
	NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
	NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
	NSSize size = image.size;
	NSRect from = center ? NSMakeRect(size.width / 4, size.height / 4, size.width / 2, size.height / 2) : NSZeroRect;
	[image drawInRect:NSMakeRect(0, 0, side, side) fromRect:from operation:NSCompositingOperationSourceOver fraction:1];
	[NSGraphicsContext restoreGraphicsState];
	return rep;
}

/// How far apart two images are: the mean difference per channel, 0 to 255, both drawn at 64 pixels.
static double FDImageDifference(NSImage *a, NSImage *b, BOOL center)
{
	const NSInteger side = 64;
	const uint8_t *one = FDIconBitmap(a, side, center).bitmapData, *two = FDIconBitmap(b, side, center).bitmapData;
	double total = 0;
	for (NSInteger i = 0; i < side * side * 4; i++) total += abs((int)one[i] - (int)two[i]);
	return total / (side * side * 4);
}

/// Identities the probe loaded, added to what +[FDIRCClientCertificate availableCertificates] returns.
static NSMutableArray *gTestIdentities;
static IMP gAvailableCertificates;

static NSArray *FDAvailableCertificatesWithTestIdentities(id self, SEL _cmd)
{
	NSMutableArray *certificates = [((NSArray *(*)(id, SEL))gAvailableCertificates)(self, _cmd) mutableCopy];
	for (id identity in gTestIdentities) {
		id certificate = [[(Class)self alloc] initWithIdentity:(__bridge SecIdentityRef)identity];
		if (certificate) [certificates addObject:certificate];
	}
	return certificates;
}

static NSButton *FDButton(NSView *view, NSString *title)
{
	if ([view isKindOfClass:[NSButton class]] && [[(NSButton *)view title] isEqualToString:title]) return (NSButton *)view;
	for (NSView *subview in view.subviews) {
		NSButton *button = FDButton(subview, title);
		if (button) return button;
	}
	return nil;
}

static void FDRunNext(void);

/// Check a condition every tenth of a second until it holds or the time runs out.
static void FDPoll(NSTimeInterval timeout, NSString *description, BOOL (^condition)(void))
{
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	__block CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent(), 0.1, 0, 0, ^(CFRunLoopTimerRef t) {
		BOOL done = condition();
		if (!done && [deadline timeIntervalSinceNow] > 0) return;
		CFRunLoopTimerInvalidate(timer);
		CFRelease(timer);
		if (!done) FDFail([@"timed out waiting for " stringByAppendingString:description]);
		FDRunNext();
	});
	CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
}

/// FDPoll for a check that can say what is still wrong: the block returns nil once it is satisfied, and a
/// timeout reports the last thing it returned.
static void FDPollProblem(NSTimeInterval timeout, NSString *description, NSString *(^problem)(void))
{
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	__block CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent(), 0.1, 0, 0, ^(CFRunLoopTimerRef t) {
		NSString *wrong = problem();
		if (wrong && [deadline timeIntervalSinceNow] > 0) return;
		CFRunLoopTimerInvalidate(timer);
		CFRelease(timer);
		if (wrong) FDFail([NSString stringWithFormat:@"timed out waiting for %@: %@", description, wrong]);
		FDRunNext();
	});
	CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
}

/// Run an IRC command. Returns NO when the command finishes later by itself (a wait).
static BOOL FDRunIRCLine(NSString *command, NSString *argument, BOOL *handled)
{
	*handled = YES;
	id adium = FDAdium();
	if ([command isEqualToString:@"irc-account"]) {
		NSArray *w = FDWords(argument, 2);
		id service = [[adium accountController] firstServiceWithServiceID:@"IRC"];
		gAccount = [[adium accountController] createAccountWithService:service UID:w[0]];
		if (!gAccounts) gAccounts = [NSMutableDictionary dictionary];
		if (gAccount) gAccounts[w[0]] = gAccount;
		[gAccount setPreference:w[1] forKey:@"Connect Host" group:@"Account Status"];
		[gAccount setPreference:@([w[2] integerValue]) forKey:@"Connect Port" group:@"Account Status"];
		// Enabled by irc-connect, not here: an enabled account takes on the current status and connects at
		// once, and the keychain lookup that starts would replace the password irc-password gives it.
		[[adium accountController] addAccount:gAccount];
		if (!gAccount) FDFail(@"could not create an IRC account");
	} else if ([command isEqualToString:@"irc-use"]) {
		id found = gAccounts[argument];
		for (id account in [[adium accountController] accounts]) {
			if (!found && [[account UID] isEqualToString:argument]) found = account;
		}
		if (found) gAccount = found;
		else FDFail([@"no account for " stringByAppendingString:argument]);
	} else if ([command isEqualToString:@"client-certificate"]) {
		NSArray *w = FDWords(argument, 1);
		NSData *data = [NSData dataWithContentsOfFile:w[0]];
		CFArrayRef items = NULL;
		OSStatus status = errSecIO;
		// In memory only: nothing is added to any keychain. Without that option (before macOS 15) the probe
		// refuses rather than import into the user's keychain.
		if (@available(macOS 15.0, *)) {
			if (data) status = SecPKCS12Import((__bridge CFDataRef)data, (__bridge CFDictionaryRef)@{(id)kSecImportExportPassphrase: w[1],
			                                                                                         (id)kSecImportToMemoryOnly: @YES}, &items);
		} else {
			FDFail(@"client-certificate needs macOS 15 to load a certificate without a keychain");
			return YES;
		}
		NSArray *imported = items ? CFBridgingRelease(items) : @[];
		id identity = imported.firstObject[(id)kSecImportItemIdentity];
		if (status != errSecSuccess || !identity) { FDFail([NSString stringWithFormat:@"could not load %@ (%d)", w[0], (int)status]); return YES; }
		if (!gTestIdentities) {
			gTestIdentities = [NSMutableArray array];
			Method method = class_getClassMethod(objc_getClass("FDIRCClientCertificate"), NSSelectorFromString(@"availableCertificates"));
			if (!method) { FDFail(@"Fadim has no FDIRCClientCertificate"); return YES; }
			gAvailableCertificates = method_setImplementation(method, (IMP)FDAvailableCertificatesWithTestIdentities);
		}
		[gTestIdentities addObject:identity];
	} else if ([command isEqualToString:@"edit-account"]) {
		[[NSNotificationCenter defaultCenter] postNotificationName:@"AIEditAccount" object:gAccount];
	} else if ([command isEqualToString:@"type-account-field"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *text = [w[1] stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
		id field = nil;
		Class editorClass = objc_getClass("AIEditAccountWindowController");
		for (NSWindow *window in [NSApp windows]) {
			id controller = window.windowController;
			if (window.isVisible && editorClass && [controller isKindOfClass:editorClass]) {
				field = [[controller valueForKey:@"accountViewController"] valueForKey:w[0]];
				if (field) [window makeFirstResponder:field];
				break;
			}
		}
		if ([field isKindOfClass:[NSTextView class]]) {
			NSTextView *view = field;
			[view selectAll:nil];
			[view insertText:text replacementRange:NSMakeRange(0, view.string.length)];
		} else if ([field isKindOfClass:[NSTextField class]]) {
			[(NSTextField *)field setStringValue:text];
			[[NSNotificationCenter defaultCenter] postNotificationName:NSControlTextDidChangeNotification object:field];
		} else {
			FDFail([@"no field in the account editor named " stringByAppendingString:w[0]]);
		}
	} else if ([command isEqualToString:@"select-tab"]) {
		for (NSTabView *tabView in FDVisibleViews([NSTabView class])) {
			for (NSTabViewItem *item in tabView.tabViewItems) {
				if (![item.label isEqualToString:argument]) continue;
				[tabView selectTabViewItem:item];
				return YES;
			}
		}
		FDFail([@"no tab " stringByAppendingString:argument]);
	} else if ([command isEqualToString:@"choose-popup"] || [command isEqualToString:@"expect-popup"]) {
		BOOL choose = [command isEqualToString:@"choose-popup"];
		for (NSPopUpButton *popUp in FDVisibleViews([NSPopUpButton class])) {
			NSMenuItem *item = [popUp itemWithTitle:argument];
			if (!item) continue;
			if (!choose) {
				if (popUp.selectedItem == item) return YES;
				continue;
			}
			if (!item.enabled) { FDFail([argument stringByAppendingString:@" is disabled"]); return YES; }
			[popUp selectItem:item];
			[popUp sendAction:popUp.action to:popUp.target];
			return YES;
		}
		FDFail([NSString stringWithFormat:@"%@: no pop-up menu %@ %@", command, choose ? @"has" : @"shows", argument]);
	} else if ([command isEqualToString:@"click-button"]) {
		for (NSButton *button in FDVisibleViews([NSButton class])) {
			if (![button.title isEqualToString:argument] || [button isKindOfClass:[NSPopUpButton class]]) continue;
			if (!button.enabled) { FDFail([argument stringByAppendingString:@" is disabled"]); return YES; }
			[button performClick:nil];
			return YES;
		}
		FDFail([@"no button " stringByAppendingString:argument]);
	} else if ([command isEqualToString:@"time-zone"]) {
		[NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:argument.integerValue * 60]];
	} else if ([command isEqualToString:@"simulate-sleep"] || [command isEqualToString:@"simulate-wake"]) {
		// The names AISleepNotification posts on the system's power events.
		[[NSNotificationCenter defaultCenter] postNotificationName:[command isEqualToString:@"simulate-sleep"] ? @"AISystemWillSleep_Notification"
		                                                                                                       : @"AISystemDidWake_Notification"
		                                                    object:nil];
	} else if ([command isEqualToString:@"simulate-unreachable"] || [command isEqualToString:@"simulate-reachable"]) {
		id plugin = [[adium componentLoader] pluginWithClassName:@"ESAccountNetworkConnectivityPlugin"];
		id monitor = [objc_getClass("AIHostReachabilityMonitor") defaultMonitor];
		SEL selector = [command isEqualToString:@"simulate-reachable"] ? NSSelectorFromString(@"hostReachabilityMonitor:hostIsReachable:")
		                                                              : NSSelectorFromString(@"hostReachabilityMonitor:hostIsNotReachable:");
		if (![plugin respondsToSelector:selector]) { FDFail(@"no network connectivity plugin"); return YES; }
		((void (*)(id, SEL, id, id))objc_msgSend)(plugin, selector, monitor, argument);
	} else if ([command isEqualToString:@"simulate-path-lost"] || [command isEqualToString:@"simulate-path-back"]) {
		id connection = [[gAccount valueForKey:@"session"] valueForKey:@"connection"];
		SEL selector = NSSelectorFromString(@"viabilityChanged:");
		if (![connection respondsToSelector:selector]) { FDFail(@"the account has no connection"); return YES; }
		((void (*)(id, SEL, BOOL))objc_msgSend)(connection, selector, [command isEqualToString:@"simulate-path-back"]);
	} else if ([command isEqualToString:@"debug-log"]) {
		// Debug logging starts off in a release build, and the debug controller watches the Write Debug
		// Log preference only once AIEnableDebugLogging() has announced it, as the hidden
		// AIEnableDebugLogging default does at launch. Checks that read the log need it written, so
		// the step fails unless a line added to the debug log reaches a log file.
		void (*enable)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "AIEnableDebugLogging");
		void (*add)(NSString *) = (void (*)(NSString *))dlsym(RTLD_DEFAULT, "AIAddDebugMessage");
		if (!enable || !add) { FDFail(@"debug-log: Fadim's debug log functions not found"); return YES; }
		enable();
		[[adium preferenceController] setPreference:@YES forKey:@"Write Debug Log" group:@"Debug Group"];
		NSString *folder = [[NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) objectAtIndex:0]
		                    stringByAppendingPathComponent:@"Logs/Fadim Debug"];
		NSString *marker = [@"probe debug-log " stringByAppendingString:[NSUUID UUID].UUIDString];
		NSData *markerData = [marker dataUsingEncoding:NSUTF8StringEncoding];
		FDPoll(10, @"a line in Fadim's debug log file", ^BOOL{
			for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL]) {
				NSData *log = [name.pathExtension isEqualToString:@"log"] ? [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]] : nil;
				if (log && [log rangeOfData:markerData options:0 range:NSMakeRange(0, log.length)].location != NSNotFound) return YES;
			}
			add(marker);
			return NO;
		});
		return NO;
	} else if ([command isEqualToString:@"irc-pref"]) {
		NSRange equals = [argument rangeOfString:@"=" options:NSBackwardsSearch];
		if (equals.location == NSNotFound) { FDFail([@"irc-pref needs key=value: " stringByAppendingString:argument]); return YES; }
		[gAccount setPreference:FDPrefValue([argument substringFromIndex:NSMaxRange(equals)])
		                 forKey:[argument substringToIndex:equals.location] group:@"Account Status"];
	} else if ([command isEqualToString:@"irc-password"]) {
		[gAccount setPasswordTemporarily:argument];
	} else if ([command isEqualToString:@"irc-connect"]) {
		FDCountEvents();
		if (![gAccount enabled]) [gAccount setEnabled:YES];
		[gAccount setShouldBeOnline:YES];
	} else if ([command isEqualToString:@"irc-disconnect"]) {
		[gAccount setShouldBeOnline:NO];
	} else if ([command isEqualToString:@"irc-expect-enabled"]) {
		if ([gAccount enabled] != [argument boolValue] || ([gAccount online] && ![argument boolValue]))
			FDFail([NSString stringWithFormat:@"account %@ is %@ and %@", [gAccount UID],
			        [gAccount enabled] ? @"enabled" : @"disabled", [gAccount online] ? @"online" : @"offline"]);
	} else if ([command isEqualToString:@"wait-online"] || [command isEqualToString:@"wait-offline"]) {
		BOOL wanted = [command isEqualToString:@"wait-online"];
		FDPoll(argument.doubleValue, command, ^BOOL{ return [gAccount online] == wanted; });
		return NO;
	} else if ([command isEqualToString:@"irc-join"]) {
		[[adium chatController] chatWithName:argument identifier:nil onAccount:gAccount chatCreationInfo:@{@"channel": argument}];
	} else if ([command isEqualToString:@"irc-query"]) {
		id chat = [[adium chatController] chatWithContact:[gAccount contactWithUID:argument]];
		[[adium interfaceController] openChat:chat];
	} else if ([command isEqualToString:@"irc-type"]) {
		NSArray *w = FDWords(argument, 1);
		id chat = FDChat(w[0]);
		id controller = [[chat chatContainer] messageViewController];
		NSTextView *entry = [controller textEntryView];
		if (!entry) { FDFail([@"no message field for " stringByAppendingString:w[0]]); return YES; }
		[[adium interfaceController] setActiveChat:chat];
		[entry setString:w[1]];
		[controller sendMessage:nil];
	} else if ([command isEqualToString:@"type-tab"]) {
		NSArray *w = FDWords(argument, 1);
		id chat = FDChat(w[0]);
		NSTextView *entry = [[[chat chatContainer] messageViewController] textEntryView];
		if (!entry) { FDFail([@"no message field for " stringByAppendingString:w[0]]); return YES; }
		[[adium interfaceController] setActiveChat:chat];
		NSWindow *window = entry.window;
		[window makeKeyAndOrderFront:nil];
		[window makeFirstResponder:entry];
		[entry setString:@""];
		[entry insertText:w[1] replacementRange:NSMakeRange(0, 0)];
		// The test app runs behind the user's apps, so the key goes straight to the field the window would give it to.
		[entry keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
		                               timestamp:[NSProcessInfo processInfo].systemUptime windowNumber:window.windowNumber
		                                 context:nil characters:@"\t" charactersIgnoringModifiers:@"\t" isARepeat:NO keyCode:48]];
		NSString *typed = [w[1] copy];
		FDWaitWithEvents(2, ^BOOL{ return ![entry.string isEqualToString:typed]; });
	} else if ([command isEqualToString:@"expect-entry"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *expected = w[1];
		NSRange space = [argument rangeOfString:@" "];
		NSString *raw = space.location == NSNotFound ? @"" : [argument substringFromIndex:NSMaxRange(space)];
		if (raw.length >= 2 && [raw hasPrefix:@"\""] && [raw hasSuffix:@"\""]) expected = [raw substringWithRange:NSMakeRange(1, raw.length - 2)];
		NSString *text = [[[[FDChat(w[0]) chatContainer] messageViewController] textEntryView] string];
		if (![text isEqualToString:expected]) FDFail([NSString stringWithFormat:@"message field of %@ holds \"%@\", expected \"%@\"", w[0], text, expected]);
	} else if ([command isEqualToString:@"expect-contact"]) {
		NSArray *w = FDWords(argument, 1);
		id contact = [gAccount contactWithUID:w[0]];
		BOOL online = [[contact valueForKey:@"online"] boolValue];
		if (online != [w[1] isEqualToString:@"online"]) FDFail([NSString stringWithFormat:@"%@ is %@, expected %@", w[0], online ? @"online" : @"offline", w[1]]);
	} else if ([command isEqualToString:@"wait-contact"]) {
		NSArray *w = FDWords(argument, 2);
		NSString *nick = w[1];
		BOOL want = [w[2] isEqualToString:@"online"];
		FDPollProblem([w[0] doubleValue], [NSString stringWithFormat:@"%@ to be %@", nick, w[2]], ^NSString *{
			BOOL online = [[[gAccount contactWithUID:nick] valueForKey:@"online"] boolValue];
			return online == want ? nil : [NSString stringWithFormat:@"%@ is %@", nick, online ? @"online" : @"offline"];
		});
		return NO;
	} else if ([command isEqualToString:@"add-contact"]) {
		id contact = [gAccount contactWithUID:argument];
		id group = [[FDAdium() contactController] groupWithUID:@"Contacts"];
		if (!contact || !group) FDFail([@"cannot add contact " stringByAppendingString:argument]);
		else [gAccount addContact:contact toGroup:group];
	} else if ([command isEqualToString:@"add-bookmark"]) {
		NSArray *w = FDWords(argument, 1);
		id chat = FDChat(w[0]);
		id group = [[FDAdium() contactController] groupWithUID:@"Bookmarks"];
		id bookmark = chat && group ? [[FDAdium() contactController] bookmarkForChat:chat inGroup:group] : nil;
		if (!bookmark) { FDFail([@"cannot bookmark " stringByAppendingString:w[0]]); return YES; }
		[bookmark setPreference:@([w[1] isEqualToString:@"autojoin"]) forKey:@"Automatically Join" group:@"List Bookmark Settings"];
	} else if ([command isEqualToString:@"wait-table-text"] || [command isEqualToString:@"choose-table-row"]) {
		BOOL choose = [command isEqualToString:@"choose-table-row"];
		NSArray *w = choose ? @[@"0", argument] : FDWords(argument, 1);
		NSString *text = w[1];
		NSString *(^find)(void) = ^NSString *{
			NSUInteger tables = 0;
			for (NSWindow *window in FDVisibleWindows()) {
				NSMutableArray *found = [NSMutableArray array];
				FDCollectViews(window.contentView, [NSTableView class], found);
				for (NSTableView *table in found) {
					// Lists (the contact list is an outline) and view-based tables give their rows another way.
					if ([table isKindOfClass:[NSOutlineView class]]) continue;
					BOOL cells = [table.dataSource respondsToSelector:@selector(tableView:objectValueForTableColumn:row:)];
					tables++;
					for (NSInteger row = 0; row < table.numberOfRows; row++) {
						for (NSUInteger index = 0; index < table.tableColumns.count; index++) {
							NSTableColumn *column = table.tableColumns[index];
							id value = cells ? [table.dataSource tableView:table objectValueForTableColumn:column row:row]
							                 : [[(NSTableCellView *)[table viewAtColumn:(NSInteger)index row:row makeIfNecessary:YES] textField] stringValue];
							if (![[value description] isEqualToString:text]) continue;
							if (choose) {
								[table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
								[table scrollRowToVisible:row];
							}
							return nil;
						}
					}
				}
			}
			return [NSString stringWithFormat:@"%lu visible tables, none has \"%@\"", (unsigned long)tables, text];
		};
		if (choose) {
			NSString *problem = find();
			if (problem) FDFail(problem);
		} else {
			FDPollProblem([w[0] doubleValue], [NSString stringWithFormat:@"a table to show \"%@\"", text], find);
			return NO;
		}
	} else if ([command isEqualToString:@"fill-password-prompt"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *password = w[1];
		Class promptClass = objc_getClass("AIPasswordPromptController");
		// A prompt answered before may take a moment to close; the next answer is for a new one.
		static NSHashTable *answered;
		if (!answered) answered = [NSHashTable weakObjectsHashTable];
		FDPollProblem([w[0] doubleValue], @"a password prompt", ^NSString *{
			for (NSWindow *window in FDVisibleWindows()) {
				id controller = window.windowController;
				if (!promptClass || ![controller isKindOfClass:promptClass] || [answered containsObject:window]) continue;
				NSTextField *field = [controller valueForKey:@"textField_password"];
				NSButton *save = [controller valueForKey:@"checkBox_savePassword"];
				// Not every prompt's nib connects button_OK; the button the user presses is the one titled OK.
				NSMutableArray *buttons = [NSMutableArray array];
				FDCollectViews(window.contentView, [NSButton class], buttons);
				NSButton *ok = nil;
				for (NSButton *button in buttons) if ([button.title isEqualToString:@"OK"]) ok = button;
				if (!field || !ok) return @"it has no password field or no OK button";
				[window makeFirstResponder:field];
				field.stringValue = password;
				[[NSNotificationCenter defaultCenter] postNotificationName:NSControlTextDidChangeNotification object:field];
				if (save.state == NSControlStateValueOn) [save performClick:nil];
				if (!ok.enabled) return @"its OK button stays disabled";
				FDReport([NSString stringWithFormat:@"password prompt \"%@\" answered", window.title]);
				[answered addObject:window];
				[ok performClick:nil];
				return nil;
			}
			return @"none is open";
		});
		return NO;
	} else if ([command isEqualToString:@"select"] || [command isEqualToString:@"activate"]) {
		id chat = FDChat(argument);
		if (!chat) { FDFail([@"no chat " stringByAppendingString:argument]); return YES; }
		[[adium interfaceController] setActiveChat:chat];
		if ([command isEqualToString:@"activate"]) [[adium interfaceController] chatDidBecomeActive:chat];
		// A reader acts on a tab once it is on screen. Its view takes its size a moment after it is shown,
		// and until then a scroll lands at a place the resize moves again.
		NSString *name = argument;
		FDPollProblem(5, [NSString stringWithFormat:@"%@ to be on screen at its size", name], ^NSString *{
			WKWebView *webView = FDWebView(FDChat(name));
			if (!webView.window || webView.isHiddenOrHasHiddenAncestor) return @"its view is not shown";
			double inner = [FDJS(FDChat(name), @"window.innerHeight") doubleValue] * webView.pageZoom;
			if (fabs(inner - NSHeight(webView.bounds)) > 1)
				return [NSString stringWithFormat:@"the page is %.0f high, its view %.0f", inner, NSHeight(webView.bounds)];
			return nil;
		});
		return NO;
	} else if ([command isEqualToString:@"wait-text"]) {
		NSArray *w = FDWords(argument, 2);
		NSString *name = w[0], *text = w[2];
		FDPoll([w[1] doubleValue], [NSString stringWithFormat:@"\"%@\" in %@", text, name], ^BOOL{
			id chat = FDChat(name);
			return chat && [FDChatText(chat) containsString:text];
		});
		return NO;
	} else if ([command isEqualToString:@"expect-no-text"]) {
		NSArray *w = FDWords(argument, 1);
		if ([FDChatText(FDChat(w[0])) containsString:w[1]]) FDFail([NSString stringWithFormat:@"%@ shows \"%@\"", w[0], w[1]]);
	} else if ([command isEqualToString:@"expect-count"]) {
		NSArray *w = FDWords(argument, 2);
		NSUInteger count = FDCount(FDChatText(FDChat(w[0])), w[2]);
		if (count != (NSUInteger)[w[1] integerValue]) FDFail([NSString stringWithFormat:@"%@ shows \"%@\" %lu times, expected %@", w[0], w[2], (unsigned long)count, w[1]]);
	} else if ([command isEqualToString:@"wait-participant"]) {
		NSArray *w = FDWords(argument, 2);
		NSString *name = w[0], *nick = w[2];
		FDPoll([w[1] doubleValue], [NSString stringWithFormat:@"%@ in %@", nick, name], ^BOOL{ return FDHasParticipant(FDChat(name), nick); });
		return NO;
	} else if ([command isEqualToString:@"wait-members"]) {
		// wait-members <chat> <timeout> <count>: the chat has that many members, and its member list
		// shows them all. Reports how long that took from this line.
		NSArray *w = FDWords(argument, 2);
		NSString *name = w[0];
		NSInteger wanted = [w[2] integerValue];
		CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
		FDPollProblem([w[1] doubleValue], [NSString stringWithFormat:@"%ld members in %@", (long)wanted, name], ^NSString *{
			id chat = FDChat(name);
			NSInteger members = (NSInteger)[[chat containedObjects] count], rows = FDMemberList(chat).numberOfRows;
			if (members == wanted && rows == wanted) {
				FDReport([NSString stringWithFormat:@"members %@ %ld after %.2fs", name, (long)wanted, CFAbsoluteTimeGetCurrent() - start]);
				return nil;
			}
			return [NSString stringWithFormat:@"%ld members, %ld rows", (long)members, (long)rows];
		});
		return NO;
	} else if ([command isEqualToString:@"scroll-members"]) {
		// Scrolls the member list from top to bottom a quarter page at a time, as a scroll gesture
		// does, drawing after each step; reports the milliseconds each step took on the main thread.
		NSOutlineView *list = FDMemberList(FDChat(argument));
		NSScrollView *scroll = list.enclosingScrollView;
		if (!scroll) {
			FDFail([@"no member list for " stringByAppendingString:argument]);
			return YES;
		}
		NSClipView *clip = scroll.contentView;
		CGFloat page = NSHeight(clip.bounds), end = NSHeight(list.frame) - page;
		NSMutableArray<NSNumber *> *steps = [NSMutableArray array];
		for (CGFloat y = 0; y <= end; y += MAX(page / 4, 1)) {
			CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
			[clip scrollToPoint:NSMakePoint(0, y)];
			[scroll reflectScrolledClipView:clip];
			[scroll.window displayIfNeeded];
			[steps addObject:@((CFAbsoluteTimeGetCurrent() - t0) * 1000)];
		}
		FDReport([NSString stringWithFormat:@"scroll-members %@ rows=%ld %@", argument, (long)list.numberOfRows, FDSpread(steps, @"ms")]);
	} else if ([command isEqualToString:@"close-chat"]) {
		id chat = FDChat(argument);
		// As the close button of its tab does.
		if (chat) ((void (*)(id, SEL, id))objc_msgSend)([adium interfaceController], NSSelectorFromString(@"closeChat:"), chat);
		else FDFail([@"no chat " stringByAppendingString:argument]);
	} else if ([command isEqualToString:@"applescript"]) {
		// AppleScript run inside Fadim and addressed to Fadim itself ("$app" is its bundle identifier), as a
		// script that tells Fadim would be, with no other app involved and nothing for macOS to ask about.
		NSString *source = [argument stringByReplacingOccurrencesOfString:@"$app" withString:[NSBundle mainBundle].bundleIdentifier];
		NSDictionary *error = nil;
		NSAppleEventDescriptor *result = [[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:&error];
		if (!result) FDFail([NSString stringWithFormat:@"AppleScript failed: %@", error[NSAppleScriptErrorMessage] ?: error]);
		else FDReport([NSString stringWithFormat:@"applescript = %@", result.stringValue ?: @""]);
	} else if ([command isEqualToString:@"raise"] || [command isEqualToString:@"lower"]) {
		// For a measurement that needs the window drawn: an app may not bring itself in front of the
		// one in use, and an occluded window is not drawn and gets no animation frames. raise floats
		// the chat's window above other apps' windows; lower puts it back.
		NSWindow *window = [FDWebView(FDChat(argument)) window];
		BOOL raise = [command isEqualToString:@"raise"];
		window.level = raise ? NSFloatingWindowLevel : NSNormalWindowLevel;
		if (raise) [window orderFrontRegardless];
	} else if ([command isEqualToString:@"window-state"]) {
		// Whether the chat's window can be seen, which timers and animation frames in its view need.
		NSWindow *window = [FDWebView(FDChat(argument)) window];
		FDReport([NSString stringWithFormat:@"window-state %@ visible=%d occluded=%d key=%d active=%d", argument, window.isVisible,
		          !(window.occlusionState & NSWindowOcclusionStateVisible), window.isKeyWindow, NSApp.isActive]);
	} else if ([command isEqualToString:@"expect-no-participant"]) {
		NSArray *w = FDWords(argument, 1);
		if (FDHasParticipant(FDChat(w[0]), w[1])) FDFail([NSString stringWithFormat:@"%@ still lists %@", w[0], w[1]]);
	} else if ([command isEqualToString:@"expect-topic"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *topic = [FDChat(w[0]) valueForProperty:@"topic"] ?: @"";
		if (![topic containsString:w[1]]) FDFail([NSString stringWithFormat:@"topic of %@ is \"%@\"", w[0], topic]);
	} else if ([command isEqualToString:@"expect-unread"]) {
		NSArray *w = FDWords(argument, 1);
		NSUInteger count = [FDChat(w[0]) unviewedContentCount];
		if (count != (NSUInteger)[w[1] integerValue]) FDFail([NSString stringWithFormat:@"%@ has %lu unread, expected %@", w[0], (unsigned long)count, w[1]]);
	} else if ([command isEqualToString:@"wait-tab-count"]) {
		NSArray *w = FDWords(argument, 3);
		NSString *name = w[1], *wanted = [NSString stringWithFormat:@"%@ %@", w[2], w[3]];
		FDPollProblem([w[0] doubleValue], [NSString stringWithFormat:@"the tab of %@ to show %@", name, wanted], ^NSString *{
			NSString *shown = FDTabCount(FDChat(name));
			return [shown isEqualToString:wanted] ? nil : [@"it shows " stringByAppendingString:shown];
		});
		return NO;
	} else if ([command isEqualToString:@"expect-flag"]) {
		NSArray *w = FDWords(argument, 2);
		id chat = FDChat(w[0]);
		NSInteger flags = [chat flagsForContact:FDParticipant(chat, w[1])];
		BOOL ok = [w[2] isEqualToString:@"op"] ? (flags & 0x4) != 0 : [w[2] isEqualToString:@"voice"] ? (flags & 0x1) != 0 : flags == 0;
		if (!ok) FDFail([NSString stringWithFormat:@"%@ in %@ has flags %ld, expected %@", w[1], w[0], (long)flags, w[2]]);
	} else if ([command isEqualToString:@"save-text"]) {
		NSArray *w = FDWords(argument, 1);
		[FDChatText(FDChat(w[0])) writeToFile:[gOut stringByAppendingPathComponent:w[1]] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	} else if ([command isEqualToString:@"stats"]) {
		task_vm_info_data_t vm;
		mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
		uint64_t footprint = (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) == KERN_SUCCESS) ? vm.phys_footprint : 0;
		struct rusage usage;
		getrusage(RUSAGE_SELF, &usage);
		double cpu = usage.ru_utime.tv_sec + usage.ru_utime.tv_usec / 1e6 + usage.ru_stime.tv_sec + usage.ru_stime.tv_usec / 1e6;
		// Message views draw in WebContent processes of their own; count their memory too.
		NSMutableSet *webPIDs = [NSMutableSet set];
		for (NSWindow *window in [NSApp windows]) FDCollectWebProcesses(window.contentView, webPIDs);
		uint64_t webFootprint = 0;
		for (NSNumber *pid in webPIDs) {
			struct rusage_info_v2 info;
			if (proc_pid_rusage(pid.intValue, RUSAGE_INFO_V2, (rusage_info_t *)&info) == 0) webFootprint += info.ri_phys_footprint;
		}
		// Open files and threads, which a leak would grow.
		int fdBytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, NULL, 0);
		struct proc_fdinfo *fdList = fdBytes > 0 ? malloc((size_t)fdBytes) : NULL;
		int fds = fdList ? proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, fdList, fdBytes) / (int)PROC_PIDLISTFD_SIZE : -1;
		free(fdList);
		struct proc_taskinfo task;
		int threads = proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &task, sizeof task) == sizeof task ? task.pti_threadnum : -1;
		FDReport([NSString stringWithFormat:@"stats %@ footprint=%.1fMB cpu=%.2fs web=%.1fMB webprocs=%lu fds=%d threads=%d", argument, footprint / 1048576.0, cpu,
		          webFootprint / 1048576.0, (unsigned long)webPIDs.count, fds, threads]);
	} else if ([command isEqualToString:@"block-main"]) {
		[NSThread sleepForTimeInterval:argument.doubleValue];
	} else if ([command isEqualToString:@"startup"]) {
		if (gLoadedAfter <= 0) FDFail(@"Fadim never posted AIApplicationDidFinishLoading");
		else FDReport([NSString stringWithFormat:@"startup %.3fs", gLoadedAfter]);
	} else if ([command isEqualToString:@"reset-events"]) {
		FDCountEvents();
		[gEvents removeAllObjects];
	} else if ([command isEqualToString:@"expect-events"]) {
		NSArray *w = FDWords(argument, 1);
		NSUInteger count = [gEvents countForObject:w[0]];
		if (count != (NSUInteger)[w[1] integerValue]) FDFail([NSString stringWithFormat:@"event %@ generated %lu times, expected %@", w[0], (unsigned long)count, w[1]]);
	} else if ([command isEqualToString:@"scroll"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *how = w[1];
		NSString *script = [how isEqualToString:@"top"] ? @"window.scrollTo(0, 0)" :
		                   [how isEqualToString:@"bottom"] ? @"window.scrollTo(0, document.body.scrollHeight)" :
		                   [NSString stringWithFormat:@"window.scrollBy(0, -%ld)", (long)[[how substringFromIndex:3] integerValue]];
		FDJS(FDChat(w[0]), script);
	} else if ([command isEqualToString:@"expect-at-bottom"] || [command isEqualToString:@"expect-not-at-bottom"]) {
		NSString *state = FDJS(FDChat(argument), @"(window.innerHeight + window.scrollY >= document.body.scrollHeight - 4) ? 'bottom' : ('at ' + window.scrollY + ' of ' + document.body.scrollHeight)");
		BOOL atBottom = [state isEqualToString:@"bottom"];
		if (atBottom != [command isEqualToString:@"expect-at-bottom"]) FDFail([NSString stringWithFormat:@"%@: %@ is %@", command, argument, state]);
		else FDReport([NSString stringWithFormat:@"scroll %@ %@", argument, state]);
	} else if ([command isEqualToString:@"user-edit-topic"]) {
		// Edits the topic as a user does: double-click it, type, press Return. The events go through
		// the window, so the page sees them as the user's own.
		NSArray *w = FDWords(argument, 1);
		id chat = FDChat(w[0]);
		NSView *webView = FDWebView(chat);
		NSString *center = FDJS(chat, @"(function () { var e = document.getElementById('topicEdit'); if (!e) return '';"
		                               " var r = e.getBoundingClientRect(); return (r.left + r.width / 2) + ',' + (r.top + r.height / 2); })()");
		if (!center.length) { FDFail([@"no topic shown in " stringByAppendingString:w[0]]); return YES; }
		NSArray *xy = [center componentsSeparatedByString:@","];
		NSPoint point = NSMakePoint([xy[0] doubleValue], [xy[1] doubleValue]);
		if (!webView.isFlipped) point.y = NSHeight(webView.bounds) - point.y;
		point = [webView convertPoint:point toView:nil];
		NSWindow *window = webView.window;
		[window makeKeyAndOrderFront:nil];
		// Queued, not sent: a mouse-down may wait in a tracking loop for its mouse-up.
		for (NSInteger clicks = 1; clicks <= 2; clicks++) {
			for (NSNumber *type in @[@(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp)]) {
				[NSApp postEvent:[NSEvent mouseEventWithType:type.unsignedIntegerValue location:point modifierFlags:0
				                                   timestamp:[NSProcessInfo processInfo].systemUptime windowNumber:window.windowNumber
				                                     context:nil eventNumber:0 clickCount:clicks pressure:1] atStart:NO];
			}
		}
		FDWaitWithEvents(5, ^BOOL{ return FDBoolIvar(webView, "_editingTopic"); });
		if (!FDBoolIvar(webView, "_editingTopic")) { FDFail(@"double-clicking the topic did not start an edit"); return YES; }
		[webView insertText:w[1]];
		[NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
		                                 timestamp:[NSProcessInfo processInfo].systemUptime windowNumber:window.windowNumber
		                                   context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36] atStart:NO];
		FDWaitWithEvents(5, ^BOOL{ return !FDBoolIvar(webView, "_editingTopic"); });
	} else if ([command isEqualToString:@"js"]) {
		NSArray *w = FDWords(argument, 1);
		FDReport([NSString stringWithFormat:@"js %@ = %@", w[0], FDJS(FDChat(w[0]), w[1])]);
	} else if ([command isEqualToString:@"wait-js"]) {
		NSArray *w = FDWords(argument, 2);
		NSString *name = w[0], *script = w[2];
		FDPoll([w[1] doubleValue], [NSString stringWithFormat:@"%@ in %@", script, name], ^BOOL{
			id chat = FDChat(name);
			return chat && [FDJS(chat, [NSString stringWithFormat:@"String(!!(%@))", script]) isEqualToString:@"true"];
		});
		return NO;
	} else if ([command isEqualToString:@"expect-previous-mark"]) {
		id webView = FDWebView(FDChat(argument));
		NSArray *locations = FDMarks(FDChat(argument));
		BOOL previous = [[webView valueForKey:@"previousMarkExists"] boolValue];
		FDReport([NSString stringWithFormat:@"marks %@ at=%@ previous=%d next=%d focus=%d", argument,
		          [locations componentsJoinedByString:@","], previous,
		          [[webView valueForKey:@"nextMarkExists"] boolValue], [[webView valueForKey:@"focusMarkExists"] boolValue]]);
		if (!previous) FDFail([@"no mark above the view in " stringByAppendingString:argument]);
	} else if ([command isEqualToString:@"jump-previous-mark"]) {
		[[[[FDChat(argument) chatContainer] messageViewController] messageDisplayController] jumpToPreviousMark];
	} else if ([command isEqualToString:@"keep-view"]) {
		// The page tells Fadim where it is at most every 50 ms, and that is where it comes back to if its
		// process ends. The view is kept once Fadim's record has caught up with the page, as it does within
		// those 50 ms whenever the view stops moving; a record that never catches up fails here.
		NSString *name = argument;
		FDPollProblem(5, [NSString stringWithFormat:@"Fadim's record of where %@ is to catch up with the page", name], ^NSString *{
			id chat = FDChat(name);
			double live = [FDJS(chat, @"window.scrollY") doubleValue];
			double recorded = [FDWebView(chat) lastScrollY];
			if (fabs(live - recorded) > 1) return [NSString stringWithFormat:@"the page is at %.0f, Fadim has %.0f", live, recorded];
			gKeptText = FDViewText(chat);
			gKeptCount++;
			[gKeptText writeToFile:[gOut stringByAppendingPathComponent:[NSString stringWithFormat:@"kept-%lu.txt", (unsigned long)gKeptCount]]
			            atomically:YES encoding:NSUTF8StringEncoding error:NULL];
			gKeptMarks = FDMarks(chat);
			gKeptScrollY = live;
			gKeptAtBottom = [FDJS(chat, @"String(document.documentElement.scrollHeight - (window.scrollY + window.innerHeight) <= 8)") isEqualToString:@"true"];
			FDReport([NSString stringWithFormat:@"kept %@: %lu characters, marks at %@, scrolled to %.0f%@", name,
			          (unsigned long)gKeptText.length, [gKeptMarks componentsJoinedByString:@","], gKeptScrollY, gKeptAtBottom ? @" (bottom)" : @""]);
			return nil;
		});
		return NO;
	} else if ([command isEqualToString:@"kill-web"]) {
		id webView = FDWebView(FDChat(argument));
		pid_t pid = [webView respondsToSelector:@selector(_webProcessIdentifier)]
			? ((pid_t (*)(id, SEL))objc_msgSend)(webView, @selector(_webProcessIdentifier)) : 0;
		if (pid <= 0 || kill(pid, SIGKILL) != 0) FDFail([NSString stringWithFormat:@"could not end the WebContent process of %@", argument]);
		else FDReport([NSString stringWithFormat:@"ended WebContent process %d of %@", pid, argument]);
	} else if ([command isEqualToString:@"expect-view-kept"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *name = w[0];
		FDPollProblem([w[1] doubleValue], [NSString stringWithFormat:@"%@ to show what it showed before", name], ^NSString *{
			id chat = FDChat(name);
			NSString *text = FDViewText(chat);
			if (![text isEqualToString:gKeptText]) {
				NSString *file = [NSString stringWithFormat:@"shown-%lu.txt", (unsigned long)gKeptCount];
				[text writeToFile:[gOut stringByAppendingPathComponent:file] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
				return [NSString stringWithFormat:@"text differs (%lu characters, kept %lu; see %@ and kept-%lu.txt)",
				        (unsigned long)text.length, (unsigned long)gKeptText.length, file, (unsigned long)gKeptCount];
			}
			NSArray<NSNumber *> *marks = FDMarks(chat);
			BOOL marksKept = marks.count == gKeptMarks.count;
			for (NSUInteger i = 0; marksKept && i < marks.count; i++)
				marksKept = fabs(marks[i].doubleValue - gKeptMarks[i].doubleValue) <= 2;
			if (!marksKept)
				return [NSString stringWithFormat:@"marks at %@, kept %@", [marks componentsJoinedByString:@","], [gKeptMarks componentsJoinedByString:@","]];
			double scrollY = [FDJS(chat, @"window.scrollY") doubleValue];
			BOOL atBottom = [FDJS(chat, @"String(document.documentElement.scrollHeight - (window.scrollY + window.innerHeight) <= 8)") isEqualToString:@"true"];
			if (gKeptAtBottom ? !atBottom : fabs(scrollY - gKeptScrollY) > 2)
				return [NSString stringWithFormat:@"scrolled to %.0f%@, kept %.0f%@", scrollY, atBottom ? @" (bottom)" : @"",
				        gKeptScrollY, gKeptAtBottom ? @" (bottom)" : @""];
			return nil;
		});
		return NO;
	} else if ([command isEqualToString:@"expect-js"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *value = FDJS(FDChat(w[0]), [NSString stringWithFormat:@"String(!!(%@))", w[1]]);
		if (![value isEqualToString:@"true"]) FDFail([NSString stringWithFormat:@"expected true in %@: %@ (got %@)", w[0], w[1], value]);
	} else if ([command isEqualToString:@"expect-notification"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *text = w[1];
		FDPoll([w[0] doubleValue], [@"notification " stringByAppendingString:text], ^BOOL{
			for (NSString *n in gNotifications) if ([n containsString:text]) return YES;
			return NO;
		});
		return NO;
	} else if ([command isEqualToString:@"prefs"]) {
		[[adium preferenceController] openPreferencesToCategoryWithIdentifier:argument];
	} else if ([command isEqualToString:@"app-pref"]) {
		// "<group> key=value", or "<group with spaces> | key=value".
		NSRange bar = [argument rangeOfString:@" | "];
		NSArray *w = bar.location == NSNotFound ? FDWords(argument, 1)
		                                        : @[[argument substringToIndex:bar.location], [argument substringFromIndex:NSMaxRange(bar)]];
		NSRange equals = [w[1] rangeOfString:@"=" options:NSBackwardsSearch];
		if (equals.location == NSNotFound) { FDFail([@"app-pref needs <group> key=value: " stringByAppendingString:argument]); return YES; }
		[[adium preferenceController] setPreference:FDPrefValue([w[1] substringFromIndex:NSMaxRange(equals)])
		                                     forKey:[w[1] substringToIndex:equals.location] group:w[0]];
	} else if ([command isEqualToString:@"old-log"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *chat = [[[objc_getClass("AILoggerPlugin") logBasePath] stringByAppendingPathComponent:@"IRC.probe"] stringByAppendingPathComponent:w[0]];
		NSString *bundle = [chat stringByAppendingPathComponent:@"old.chatlog"];
		NSString *file = [bundle stringByAppendingPathComponent:@"old.xml"];
		// Private like the logs Fadim writes: the harness checks every log's permissions.
		[[NSFileManager defaultManager] createDirectoryAtPath:bundle withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:NULL];
		[[NSFileManager defaultManager] createFileAtPath:file contents:[@"<chat/>" dataUsingEncoding:NSUTF8StringEncoding] attributes:@{NSFilePosixPermissions: @0600}];
		NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-[w[1] doubleValue] * 86400];
		[[NSFileManager defaultManager] setAttributes:@{NSFileModificationDate: date} ofItemAtPath:file error:NULL];
		[[NSFileManager defaultManager] setAttributes:@{NSFileModificationDate: date} ofItemAtPath:bundle error:NULL];
	} else if ([command isEqualToString:@"wait-icon"] || [command isEqualToString:@"wait-icon-unlike"]) {
		NSArray *w = FDWords(argument, 3);
		BOOL like = [command isEqualToString:@"wait-icon"];
		NSArray *part = [w[1] componentsSeparatedByString:@":"];
		NSString *what = part[0], *path = w[3];
		BOOL center = part.count > 1 && [part[1] isEqualToString:@"center"];
		double bound = [w[2] doubleValue];
		BOOL kept = [path hasPrefix:@"@"];
		NSImage *picture = kept ? gKeptIcons[[path substringFromIndex:1]] : [[NSImage alloc] initWithContentsOfFile:path];
		if (!picture) { FDFail([@"cannot read the picture " stringByAppendingString:path]); return YES; }
		NSString *name = kept ? path : [path.stringByDeletingLastPathComponent.lastPathComponent stringByAppendingPathComponent:path.lastPathComponent];
		FDPollProblem([w[0] doubleValue], [NSString stringWithFormat:@"the %@ icon to %@ %@", what, like ? @"look like" : @"differ from", name], ^NSString *{
			NSImage *icon = FDIcon(what);
			if (!icon) return [NSString stringWithFormat:@"there is no %@ icon", what];
			double difference = FDImageDifference(icon, picture, center);
			if (like ? difference > bound : difference < bound) return [NSString stringWithFormat:@"it differs by %.1f", difference];
			FDReport([NSString stringWithFormat:@"icon %@ %@ %@: differs by %.1f", w[1], like ? @"is" : @"is not", name, difference]);
			return nil;
		});
		return NO;
	} else if ([command isEqualToString:@"keep-icon"]) {
		NSArray *w = FDWords(argument, 1);
		NSImage *icon = FDIcon(w[1]);
		if (!icon) { FDFail([@"there is no icon for " stringByAppendingString:w[1]]); return YES; }
		if (!gKeptIcons) gKeptIcons = [NSMutableDictionary dictionary];
		gKeptIcons[w[0]] = [icon copy];
	} else if ([command isEqualToString:@"save-icon"]) {
		NSArray *w = FDWords(argument, 1);
		NSImage *icon = FDIcon(w[0]);
		if (!icon) { FDFail([@"there is no icon for " stringByAppendingString:w[0]]); return YES; }
		NSData *png = [FDIconBitmap(icon, 256, NO) representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
		[png writeToFile:[gOut stringByAppendingPathComponent:w[1]] atomically:YES];
	} else if ([command isEqualToString:@"log-search"] || [command isEqualToString:@"log-type-search"]) {
		NSArray *w = FDWords(argument, 2);
		NSWindowController *viewer = FDLogViewer();
		if (!viewer) { FDFail(@"the transcript viewer is not open"); return YES; }
		NSSearchField *field = [viewer valueForKey:@"searchField_logs"];
		NSTextField *progress = [viewer valueForKey:@"textField_progress"];
		NSString *text = w[2];
		CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
		if ([command isEqualToString:@"log-type-search"]) {
			[text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
			                      usingBlock:^(NSString *letter, NSRange range, NSRange enclosing, BOOL *stop) {
				field.stringValue = [text substringToIndex:NSMaxRange(range)];
				[NSApp sendAction:field.action to:field.target from:field];
			}];
		} else {
			field.stringValue = text;
			[NSApp sendAction:field.action to:field.target from:field];
		}
		NSString *done = [NSString stringWithFormat:@"Search for '%@' complete", text];
		NSString *file = w[1];
		FDPollProblem([w[0] doubleValue], [NSString stringWithFormat:@"the search for %@ to finish", text], ^NSString *{
			NSString *shown = progress.stringValue;
			// The viewer can still show the last search as complete while it starts the next one.
			BOOL busy = [[viewer valueForKey:@"searching"] boolValue] || [[[viewer valueForKey:@"plugin"] valueForKey:@"isIndexing"] boolValue];
			if (![shown containsString:done] || busy) return [@"it shows: " stringByAppendingString:shown];
			NSTableView *table = [viewer valueForKey:@"tableView_results"];
			NSMutableArray *rows = [NSMutableArray array];
			for (NSInteger row = 0; row < table.numberOfRows; row++) {
				NSMutableArray *cells = [NSMutableArray array];
				for (NSString *column in @[@"To", @"From", @"Date"]) {
					NSTableColumn *tableColumn = [table tableColumnWithIdentifier:column];
					id value = tableColumn ? [table.dataSource tableView:table objectValueForTableColumn:tableColumn row:row] : nil;
					[cells addObject:[value description] ?: @""];
				}
				[rows addObject:[cells componentsJoinedByString:@" | "]];
			}
			[[rows componentsJoinedByString:@"\n"] writeToFile:[gOut stringByAppendingPathComponent:file] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
			FDReport([NSString stringWithFormat:@"log-search %@: %lu results in %.2fs", text, (unsigned long)rows.count, CFAbsoluteTimeGetCurrent() - start]);
			return nil;
		});
		return NO;
	} else if ([command isEqualToString:@"log-open"]) {
		NSArray *w = FDWords(argument, 1);
		NSWindowController *viewer = FDLogViewer();
		NSTableView *table = [viewer valueForKey:@"tableView_results"];
		NSTextView *content = [viewer valueForKey:@"textView_content"];
		NSInteger found = -1;
		for (NSInteger row = 0; row < table.numberOfRows && found < 0; row++) {
			for (NSTableColumn *column in table.tableColumns) {
				id value = [table.dataSource tableView:table objectValueForTableColumn:column row:row];
				if ([[value description] containsString:w[1]]) { found = row; break; }
			}
		}
		if (found < 0) { FDFail([@"no transcript result shows " stringByAppendingString:w[1]]); return YES; }
		// Selecting the row already selected shows nothing new, so start from no selection.
		[table deselectAll:nil];
		content.string = @"";
		[table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)found] byExtendingSelection:NO];
		// The viewer shows "Loading..." while it renders the transcript on another thread.
		FDPoll([w[0] doubleValue], @"the transcript to show", ^BOOL{
			NSOperation *rendering = [viewer valueForKey:@"displayOperation"];
			return (!rendering || rendering.isFinished) && content.string.length > 0 && ![content.string isEqualToString:@"Loading..."];
		});
		return NO;
	} else if ([command isEqualToString:@"expect-log-content"]) {
		NSTextView *content = [FDLogViewer() valueForKey:@"textView_content"];
		if (![content.string containsString:argument])
			FDFail([NSString stringWithFormat:@"the transcript shown lacks \"%@\" (it begins \"%@\")", argument,
			        [content.string substringToIndex:MIN((NSUInteger)200, content.string.length)]]);
	} else if ([command isEqualToString:@"wait-log-gone"] || [command isEqualToString:@"expect-log"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *chat = [[[objc_getClass("AILoggerPlugin") logBasePath] stringByAppendingPathComponent:@"IRC.probe"] stringByAppendingPathComponent:w[[command isEqualToString:@"expect-log"] ? 0 : 1]];
		if ([command isEqualToString:@"expect-log"]) {
			if (![[NSFileManager defaultManager] fileExistsAtPath:chat]) FDFail([@"log is gone: " stringByAppendingString:w[0]]);
		} else {
			FDPoll([w[0] doubleValue], [@"log deleted: " stringByAppendingString:w[1]], ^BOOL{
				return ![[NSFileManager defaultManager] fileExistsAtPath:chat];
			});
			return NO;
		}
	} else if ([command isEqualToString:@"expect-no-control-text"]) {
		NSRange bar = [argument rangeOfString:@" | "];
		NSString *title = bar.location == NSNotFound ? @"" : [argument substringToIndex:bar.location];
		NSString *text = bar.location == NSNotFound ? argument : [argument substringFromIndex:NSMaxRange(bar)];
		for (NSWindow *window in NSApp.windows) {
			if (window.visible && [window.title isEqualToString:title] && FDViewShowsText(window.contentView, text)) {
				FDFail([NSString stringWithFormat:@"\"%@\" shows %@", title, text]);
			}
		}
	} else if ([command isEqualToString:@"get-info"]) {
		id object = [FDChat(argument) valueForKey:@"listObject"];
		Class inspector = objc_getClass("AIContactInfoWindowController");
		if (object && inspector) ((id (*)(id, SEL, id))objc_msgSend)(inspector, NSSelectorFromString(@"showInfoWindowForListObject:"), object);
		else FDFail([@"no contact to inspect for " stringByAppendingString:argument]);
	} else if ([command isEqualToString:@"expect-control-text"]) {
		NSRange bar = [argument rangeOfString:@" | "];
		NSString *title = bar.location == NSNotFound ? @"" : [argument substringToIndex:bar.location];
		NSString *text = bar.location == NSNotFound ? argument : [argument substringFromIndex:NSMaxRange(bar)];
		BOOL found = NO;
		for (NSWindow *window in NSApp.windows) {
			if (window.visible && [window.title isEqualToString:title] && FDViewShowsText(window.contentView, text)) found = YES;
		}
		if (!found) FDFail([NSString stringWithFormat:@"no visible control in \"%@\" shows %@", title, text]);
	} else if ([command isEqualToString:@"save-menus"]) {
		NSMutableString *text = [NSMutableString string];
		for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
			[text appendFormat:@"%@\n", top.submenu.title];
			FDDescribeMenu(top.submenu, 1, text);
		}
		[text writeToFile:[gOut stringByAppendingPathComponent:argument] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	} else if ([command isEqualToString:@"check-menus"]) {
		NSMutableArray<NSString *> *problems = [NSMutableArray array];
		for (NSMenuItem *top in NSApp.mainMenu.itemArray)
			if (top.submenu) FDCheckMenu(top.submenu, top.submenu.title, problems);
		for (NSString *problem in problems) FDFail([@"menu: " stringByAppendingString:problem]);
	} else if ([command isEqualToString:@"expect-no-notification"]) {
		for (NSString *n in gNotifications) {
			if ([n containsString:argument]) FDFail([NSString stringWithFormat:@"unexpected notification: %@", n]);
		}
	} else if ([command isEqualToString:@"wait-chat"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *name = w[1];
		FDPoll([w[0] doubleValue], [@"chat " stringByAppendingString:name], ^BOOL{ return FDChat(name) != nil; });
		return NO;
	} else if ([command isEqualToString:@"open-url"]) {
		NSAppleEventDescriptor *event = [NSAppleEventDescriptor appleEventWithEventClass:kInternetEventClass eventID:kAEGetURL
		                                                                targetDescriptor:nil returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
		[event setParamDescriptor:[NSAppleEventDescriptor descriptorWithString:argument] forKeyword:keyDirectObject];
		// The handler Fadim registers for kAEGetURL with NSAppleEventManager.
		[(id)[NSApp delegate] handleURLEvent:event withReplyEvent:[NSAppleEventDescriptor nullDescriptor]];
	} else if ([command isEqualToString:@"expect-alert"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *text = w[1];
		FDPollProblem([w[0] doubleValue], [@"alert " stringByAppendingString:text], ^NSString *{
			NSWindow *window = FDAlertWindow();
			NSString *shown = window ? FDWindowText(window.contentView) : nil;
			if ([shown containsString:text]) return nil;
			return shown ? [@"the alert says " stringByAppendingString:[shown stringByReplacingOccurrencesOfString:@"\n" withString:@" | "]] : @"no alert is up";
		});
		return NO;
	} else if ([command isEqualToString:@"expect-no-alert"]) {
		for (NSWindow *window in [FDVisibleWindows() arrayByAddingObjectsFromArray:NSApp.modalWindow ? @[NSApp.modalWindow] : @[]]) {
			if ([FDWindowText(window.contentView) containsString:argument]) FDFail([@"a window shows " stringByAppendingString:argument]);
		}
	} else if ([command isEqualToString:@"simulate-foreground"]) {
		// AppKit can refuse activation. Leave the system's focus and Fadim's tab selection alone.
		Class plugin = objc_getClass("FDNotificationsPlugin");
		Method active = plugin ? class_getInstanceMethod(plugin, sel_registerName("applicationIsActive")) : NULL;
		if (active) method_setImplementation(active, imp_implementationWithBlock(^BOOL(id self) { return YES; }));
		else FDFail(@"cannot simulate an active app for notifications");
		// The chat window can still lose the system's focus, to an app the user is working in. Fadim then has no
		// active chat, which is right for an app that is not in front but not for one that is to look so.
		Class chatWindow = objc_getClass("AIMessageWindowController");
		Method resign = chatWindow ? class_getInstanceMethod(chatWindow, @selector(windowDidResignKey:)) : NULL;
		if (resign) method_setImplementation(resign, imp_implementationWithBlock(^(id self, NSNotification *note) {
			FDReport(@"simulate-foreground: the chat window lost the system's focus; Fadim is not told");
		}));
		else FDFail(@"cannot keep the chat active while an active app is simulated");
	} else if ([command isEqualToString:@"deactivate"]) {
		// Put Fadim behind other apps, as when someone works elsewhere. Fadim notifies only for chats
		// that are not in front of the user. -deactivate can leave an app in front when nothing else takes
		// over, so hide Fadim, then show its windows again without making it active.
		if (NSApp.isActive) {
			FDReport(@"deactivate: Fadim was in front");
			[NSApp hide:nil];
			FDPoll(10, @"Fadim to leave the front", ^BOOL{
				if (NSApp.isActive) return NO;
				if (NSApp.isHidden) [NSApp unhideWithoutActivation];
				return !NSApp.isHidden && !NSApp.isActive;
			});
			return NO;
		}
	} else if ([command isEqualToString:@"expect-view-fills"]) {
		// The message view and member list fill the chat's tab: no empty space above them.
		WKWebView *webView = FDWebView(FDChat(argument));
		NSView *tab = webView.superview;
		while (tab && ![tab isKindOfClass:[NSTabView class]]) tab = tab.superview;
		if (!tab || !webView.window) { FDFail([argument stringByAppendingString:@": its message view is not in a window"]); return YES; }
		NSRect web = [webView convertRect:webView.bounds toView:nil], area = [tab convertRect:tab.bounds toView:nil];
		if (NSMaxY(web) < NSMaxY(area) - 4)
			FDFail([NSString stringWithFormat:@"%@: its message view ends %.0f points below the top of its tab (view %@, tab %@)",
			        argument, NSMaxY(area) - NSMaxY(web), NSStringFromRect(web), NSStringFromRect(area)]);
	} else if ([command isEqualToString:@"resize-window"]) {
		NSArray *w = FDWords(argument, 2);
		NSWindow *window = ((NSView *)FDWebView(FDChat(w[0]))).window;
		if (!window) { FDFail([w[0] stringByAppendingString:@": its message view is not in a window"]); return YES; }
		NSRect frame = window.frame;
		CGFloat height = [w[2] doubleValue];
		frame.origin.y += NSHeight(frame) - height;
		frame.size = NSMakeSize([w[1] doubleValue], height);
		[window setFrame:frame display:YES];
	} else if ([command isEqualToString:@"signal"]) {
		[[NSData data] writeToFile:[gOut stringByAppendingPathComponent:[@"signal-" stringByAppendingString:argument]] atomically:YES];
	} else if ([command isEqualToString:@"wait-file"]) {
		NSArray *w = FDWords(argument, 1);
		NSString *path = [gOut stringByAppendingPathComponent:[@"go-" stringByAppendingString:w[1]]];
		FDPoll([w[0] doubleValue], path.lastPathComponent, ^BOOL{ return [[NSFileManager defaultManager] fileExistsAtPath:path]; });
		return NO;
	} else if ([command isEqualToString:@"alert-button"]) {
		NSWindow *window = FDAlertWindow();
		NSButton *button = window ? FDButton(window.contentView, argument) : nil;
		if (button) [button performClick:nil];
		else FDFail([@"no alert button " stringByAppendingString:argument]);
	} else {
		*handled = NO;
	}
	return YES;
}

/// Chooses a menu item as a person would. While an alert is still up (one an earlier line answered
/// may not have closed yet) menus cannot be used, so this waits for it to close. The script goes on
/// while an alert or panel the item opens is up: the next line is queued before the item runs, so a
/// modal session the item starts runs it, and an item that opens no modal session finishes first.
static void FDChooseMenuItem(NSMenuItem *item, CFAbsoluteTime deadline)
{
	if (NSApp.modalWindow && CFAbsoluteTimeGetCurrent() < deadline) {
		CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.05, 0, 0, 0, ^(CFRunLoopTimerRef t) {
			FDChooseMenuItem(item, deadline);
		});
		CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
		CFRelease(timer);
		return;
	}
	CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ FDRunNext(); });
	CFRunLoopWakeUp(CFRunLoopGetMain());
	if (NSApp.modalWindow) {
		FDFail([@"an alert stayed up, so no menu item could be chosen: " stringByAppendingString:FDWindowText(NSApp.modalWindow.contentView)]);
		return;
	}
	// Opening a menu validates its items; a disabled one does nothing when chosen. During an alert
	// AppKit disables the items, and they stay so until the menu is validated again.
	[item.menu update];
	if (!item.isEnabled) {
		FDFail([@"the menu item is disabled: " stringByAppendingString:item.title]);
		return;
	}
	[item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
}

static void FDRunLine(NSString *line)
{
	NSRange space = [line rangeOfString:@" "];
	NSString *command = space.location == NSNotFound ? line : [line substringToIndex:space.location];
	NSString *argument = space.location == NSNotFound ? @"" : [line substringFromIndex:space.location + 1];
	static CFAbsoluteTime start;
	if (!start) start = CFAbsoluteTimeGetCurrent();
	FDReport([NSString stringWithFormat:@"> %@  [%.1fs]", line, CFAbsoluteTimeGetCurrent() - start]);

	if ([command isEqualToString:@"wait"]) {
		CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + argument.doubleValue, 0, 0, 0, ^(CFRunLoopTimerRef t) { FDRunNext(); });
		CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
		return;
	} else if ([command isEqualToString:@"snapshot"]) {
		FDSnapshot(argument);
	} else if ([command isEqualToString:@"menu"]) {
		NSMenuItem *item = FDMenuItem(argument);
		if (!item) {
			FDFail([@"no menu item " stringByAppendingString:argument]);
		} else {
			FDChooseMenuItem(item, CFAbsoluteTimeGetCurrent() + 10);
			return;
		}
	} else if ([command isEqualToString:@"expect-window"]) {
		BOOL found = NO;
		for (NSWindow *window in FDVisibleWindows()) found |= [window.title isEqualToString:argument];
		if (!found) FDFail([@"no window titled " stringByAppendingString:argument]);
	} else if ([command isEqualToString:@"quit"]) {
		// Write the preferences still waiting to be saved, as quitting Fadim does, so a later run on a kept
		// home starts from them.
		[[FDAdium() preferenceController] controllerWillClose];
		FDReport([NSString stringWithFormat:@"done failures=%lu", (unsigned long)gFailures]);
		exit(gFailures ? 1 : 0);
	} else {
		BOOL handled = NO;
		BOOL finished = FDRunIRCLine(command, argument, &handled);
		if (!handled) FDFail([@"unknown command " stringByAppendingString:command]);
		if (!finished) return;
	}
	CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ FDRunNext(); });
	CFRunLoopWakeUp(CFRunLoopGetMain());
}

static void FDRunNext(void)
{
	while (gLines.count) {
		NSString *line = [gLines.firstObject stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
		[gLines removeObjectAtIndex:0];
		if (line.length == 0 || [line hasPrefix:@"#"]) continue;
		FDRunLine(line);
		return;
	}
}

/// When the kernel started this process, so start-up time includes dyld and everything before main().
static CFAbsoluteTime FDProcessStart(void)
{
	struct kinfo_proc info;
	size_t size = sizeof(info);
	int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
	if (sysctl(name, 4, &info, &size, NULL, 0) != 0) return CFAbsoluteTimeGetCurrent();
	struct timeval start = info.kp_proc.p_starttime;
	return start.tv_sec + start.tv_usec / 1e6 - kCFAbsoluteTimeIntervalSince1970;
}

__attribute__((constructor))
static void FDUIProbeStart(void)
{
	NSString *script = [[[NSProcessInfo processInfo] environment] objectForKey:@"FADIM_PROBE_SCRIPT"];
	gOut = [[[NSProcessInfo processInfo] environment] objectForKey:@"FADIM_PROBE_OUT"];
	if (!script || !gOut) return;
	// Tests run in a copy of Fadim with its own bundle identifier, whose preferences are its own, and
	// a throwaway home folder for its files. Anywhere else the probe would drive a Fadim someone uses
	// and write its preferences, so it stops the app before it starts.
	NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
	NSString *home = [[[NSProcessInfo processInfo] environment] objectForKey:@"CFFIXED_USER_HOME"];
	NSMutableArray *refused = [NSMutableArray array];
	if (![bundleID isEqualToString:@"io.github.v0id-user.fadim.tests"])
		[refused addObject:[NSString stringWithFormat:@"the app's bundle identifier is %@, not the test copy's", bundleID]];
	if (home.length == 0)
		[refused addObject:@"CFFIXED_USER_HOME does not give a throwaway home folder"];
	if (refused.count) {
		[[NSFileManager defaultManager] createDirectoryAtPath:gOut withIntermediateDirectories:YES attributes:nil error:NULL];
		FDReport([@"FAIL probe refused to run: " stringByAppendingString:[refused componentsJoinedByString:@"; "]]);
		_exit(3);
	}
	// The probe belongs in Fadim only. Where SIP does not strip DYLD_* variables (CI runners), a
	// process Fadim starts, such as osascript, would otherwise try to load it too and die.
	unsetenv("DYLD_INSERT_LIBRARIES");
	CFAbsoluteTime processStart = FDProcessStart();
	[[NSNotificationCenter defaultCenter] addObserverForName:@"AIApplicationDidFinishLoading" object:nil queue:nil
	                                              usingBlock:^(NSNotification *note) {
		if (gLoadedAfter <= 0) gLoadedAfter = CFAbsoluteTimeGetCurrent() - processStart;
	}];
	[[NSFileManager defaultManager] createDirectoryAtPath:gOut withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *text = [NSString stringWithContentsOfFile:script encoding:NSUTF8StringEncoding error:NULL];
	gLines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
	FDReport(@"probe loaded");
	// A test never reaches a keychain. Every password Fadim stores or looks up goes through
	// +[AIKeychain defaultKeychain_error:]; here it gets none, as from an empty keychain, so a lookup
	// finds nothing and a save keeps nothing. Tests give passwords with irc-password, in memory.
	Class keychain = objc_getClass("AIKeychain");
	Method defaultKeychain = keychain ? class_getClassMethod(keychain, sel_registerName("defaultKeychain_error:")) : NULL;
	if (defaultKeychain) {
		method_setImplementation(defaultKeychain, imp_implementationWithBlock(^id(id self, NSError **outError) {
			if (outError) *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:errSecItemNotFound userInfo:nil];
			return nil;
		}));
	} else {
		FDFail(@"cannot keep Fadim away from the keychain");
	}
	gNotifications = [NSMutableArray array];
	Class plugin = objc_getClass("FDNotificationsPlugin");
	Method deliver = plugin ? class_getInstanceMethod(plugin, sel_registerName("deliverRequest:")) : NULL;
	if (deliver) {
		method_setImplementation(deliver, imp_implementationWithBlock(^(id self, UNNotificationRequest *request) {
			NSString *line = [NSString stringWithFormat:@"%@\n%@", request.content.title, request.content.body];
			[gNotifications addObject:line];
			FDReport([@"notification: " stringByAppendingString:[line stringByReplacingOccurrencesOfString:@"\n" withString:@" | "]]);
		}));
	} else {
		FDFail(@"cannot replace notification delivery");
	}
	// Start once the app has finished loading its components, or after 60 seconds. A timer in the
	// common modes also fires while a modal panel runs, so a launch that stops in an alert is still
	// reported instead of hanging the test.
	CFAbsoluteTime giveUp = CFAbsoluteTimeGetCurrent() + 60;
	CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.5, 0.25, 0, 0, ^(CFRunLoopTimerRef t) {
		id delegate = [NSApp delegate];
		BOOL loaded = delegate && [[delegate valueForKey:@"completedApplicationLoad"] boolValue];
		if (!loaded && !NSApp.modalWindow && CFAbsoluteTimeGetCurrent() < giveUp) return;
		CFRunLoopTimerInvalidate(t);
		FDReport([NSString stringWithFormat:@"launched loaded=%d modal=%@", loaded, [NSApp modalWindow].title ?: @"none"]);
		FDRunNext();
	});
	CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
}
