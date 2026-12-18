/*
 * Fadim is distributed under the GNU General Public License, version 2 or later.
 * See the COPYING file included with this source distribution.
 */

#import "FDIRCChannelListWindowController.h"
#import "ESIRCAccount.h"
#import <Adium/AIChatControllerProtocol.h>
#import <Adium/AIInterfaceControllerProtocol.h>
#import <Adium/AIService.h>

static NSString *const FDChannelColumn = @"channel";
static NSString *const FDUsersColumn = @"users";
static NSString *const FDTopicColumn = @"topic";

@interface FDIRCChannelListWindowController () <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSSearchFieldDelegate>
@end

@implementation FDIRCChannelListWindowController {
	__weak ESIRCAccount *_account;
	NSMutableArray<NSDictionary *> *_entries;
	NSArray<NSDictionary *> *_shown;
	NSTableView *_tableView;
	NSSearchField *_searchField;
	NSTextField *_statusField;
	NSProgressIndicator *_spinner;
	NSButton *_joinButton;
	BOOL _loading;
	BOOL _needsRefresh;
}

+ (NSMapTable<ESIRCAccount *, FDIRCChannelListWindowController *> *)controllers
{
	static NSMapTable *controllers;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ controllers = [NSMapTable weakToStrongObjectsMapTable]; });
	return controllers;
}

+ (instancetype)controllerForAccount:(ESIRCAccount *)account
{
	FDIRCChannelListWindowController *controller = [[self controllers] objectForKey:account];
	if (!controller) {
		controller = [[self alloc] initWithAccount:account];
		[[self controllers] setObject:controller forKey:account];
	}
	return controller;
}

- (instancetype)initWithAccount:(ESIRCAccount *)account
{
	NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560, 420)
	                                               styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable)
	                                                 backing:NSBackingStoreBuffered
	                                                   defer:YES];
	if ((self = [super initWithWindow:window])) {
		_account = account;
		_entries = [NSMutableArray array];
		_shown = @[];
		window.title = [NSString stringWithFormat:AILocalizedString(@"Channels on %@", nil), account.host ?: account.formattedUID];
		window.minSize = NSMakeSize(380, 240);
		window.releasedWhenClosed = NO;
		window.delegate = self;
		[window setFrameAutosaveName:@"FDIRCChannelList"];
		[self buildContent];
		[window center];
	}
	return self;
}

- (void)buildContent
{
	NSView *content = self.window.contentView;

	_searchField = [[NSSearchField alloc] init];
	_searchField.placeholderString = AILocalizedString(@"Search channels and topics", nil);
	_searchField.delegate = self;
	_searchField.target = self;
	_searchField.action = @selector(filterChanged:);
	_searchField.translatesAutoresizingMaskIntoConstraints = NO;

	NSButton *refresh = [NSButton buttonWithTitle:AILocalizedString(@"Refresh", nil) target:self action:@selector(refresh:)];
	refresh.translatesAutoresizingMaskIntoConstraints = NO;

	_tableView = [[NSTableView alloc] init];
	_tableView.usesAlternatingRowBackgroundColors = YES;
	_tableView.allowsMultipleSelection = YES;
	_tableView.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
	_tableView.dataSource = self;
	_tableView.delegate = self;
	_tableView.target = self;
	_tableView.doubleAction = @selector(join:);
	_tableView.autosaveName = @"FDIRCChannelListTable";
	_tableView.autosaveTableColumns = YES;
	[self addColumn:FDChannelColumn title:AILocalizedString(@"Channel", nil) width:150 ascending:YES];
	[self addColumn:FDUsersColumn title:AILocalizedString(@"Users", nil) width:60 ascending:NO];
	[self addColumn:FDTopicColumn title:AILocalizedString(@"Topic", nil) width:320 ascending:YES];
	_tableView.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:FDUsersColumn ascending:NO]];

	NSScrollView *scrollView = [[NSScrollView alloc] init];
	scrollView.documentView = _tableView;
	scrollView.hasVerticalScroller = YES;
	scrollView.hasHorizontalScroller = YES;
	scrollView.autohidesScrollers = YES;
	scrollView.borderType = NSBezelBorder;
	scrollView.translatesAutoresizingMaskIntoConstraints = NO;

	_spinner = [[NSProgressIndicator alloc] init];
	_spinner.style = NSProgressIndicatorStyleSpinning;
	_spinner.controlSize = NSControlSizeSmall;
	_spinner.displayedWhenStopped = NO;
	_spinner.translatesAutoresizingMaskIntoConstraints = NO;

	_statusField = [NSTextField labelWithString:@""];
	_statusField.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
	_statusField.textColor = [NSColor secondaryLabelColor];
	_statusField.lineBreakMode = NSLineBreakByTruncatingTail;
	_statusField.translatesAutoresizingMaskIntoConstraints = NO;

	_joinButton = [NSButton buttonWithTitle:AILocalizedString(@"Join", nil) target:self action:@selector(join:)];
	_joinButton.keyEquivalent = @"\r";
	_joinButton.enabled = NO;
	_joinButton.translatesAutoresizingMaskIntoConstraints = NO;

	for (NSView *view in @[_searchField, refresh, scrollView, _spinner, _statusField, _joinButton]) [content addSubview:view];

	NSDictionary *views = NSDictionaryOfVariableBindings(_searchField, refresh, scrollView, _spinner, _statusField, _joinButton);
	[content addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|-12-[_searchField]-8-[refresh]-12-|" options:NSLayoutFormatAlignAllCenterY metrics:nil views:views]];
	[content addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|-12-[scrollView]-12-|" options:0 metrics:nil views:views]];
	[content addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|-12-[_spinner]-6-[_statusField]-(>=8)-[_joinButton]-12-|" options:NSLayoutFormatAlignAllCenterY metrics:nil views:views]];
	[content addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"V:|-12-[_searchField]-8-[scrollView]-8-[_joinButton]-12-|" options:0 metrics:nil views:views]];
	[_statusField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
}

- (void)addColumn:(NSString *)identifier title:(NSString *)title width:(CGFloat)width ascending:(BOOL)ascending
{
	NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:identifier];
	column.title = title;
	column.width = width;
	column.minWidth = 40;
	column.sortDescriptorPrototype = [NSSortDescriptor sortDescriptorWithKey:identifier ascending:ascending
	                                                                selector:[identifier isEqualToString:FDUsersColumn] ? @selector(compare:) : @selector(localizedCaseInsensitiveCompare:)];
	if ([identifier isEqualToString:FDUsersColumn]) {
		NSNumberFormatter *formatter = [[NSNumberFormatter alloc] init];
		formatter.numberStyle = NSNumberFormatterDecimalStyle;
		[column.dataCell setFormatter:formatter];
		[column.dataCell setAlignment:NSTextAlignmentRight];
	}
	[_tableView addTableColumn:column];
}

#pragma mark Loading

- (void)beginLoading
{
	[_entries removeAllObjects];
	_loading = YES;
	[_spinner startAnimation:nil];
	[self refreshShownEntries];
}

- (void)addEntries:(NSArray<NSDictionary *> *)entries complete:(BOOL)complete
{
	[_entries addObjectsFromArray:entries];
	if (complete) {
		_loading = NO;
		[_spinner stopAnimation:nil];
	}
	// Large networks send tens of thousands of channels; redraw at most a few times a second.
	if (complete) {
		[self refreshShownEntries];
	} else if (!_needsRefresh) {
		_needsRefresh = YES;
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
			if (self->_needsRefresh) [self refreshShownEntries];
		});
	}
}

- (void)refreshShownEntries
{
	_needsRefresh = NO;
	NSString *filter = [_searchField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
	NSArray *shown = _entries;
	if (filter.length) {
		NSPredicate *predicate = [NSPredicate predicateWithFormat:@"channel CONTAINS[cd] %@ OR topic CONTAINS[cd] %@", filter, filter];
		shown = [_entries filteredArrayUsingPredicate:predicate];
	}
	NSArray *selected = [self selectedChannels];
	_shown = [shown sortedArrayUsingDescriptors:_tableView.sortDescriptors];
	[_tableView reloadData];

	NSMutableIndexSet *reselect = [NSMutableIndexSet indexSet];
	[_shown enumerateObjectsUsingBlock:^(NSDictionary *entry, NSUInteger index, BOOL *stop) {
		if ([selected containsObject:entry[FDChannelColumn]]) [reselect addIndex:index];
	}];
	[_tableView selectRowIndexes:reselect byExtendingSelection:NO];

	NSString *count = [NSNumberFormatter localizedStringFromNumber:@(_entries.count) numberStyle:NSNumberFormatterDecimalStyle];
	if (_loading) {
		_statusField.stringValue = [NSString stringWithFormat:AILocalizedString(@"Loading\u2026 %@ channels so far", nil), count];
	} else if (filter.length) {
		_statusField.stringValue = [NSString stringWithFormat:AILocalizedString(@"%lu of %@ channels", nil), (unsigned long)_shown.count, count];
	} else {
		_statusField.stringValue = [NSString stringWithFormat:AILocalizedString(@"%@ channels", nil), count];
	}
	[self updateJoinButton];
}

- (NSArray<NSString *> *)selectedChannels
{
	NSMutableArray *channels = [NSMutableArray array];
	[_tableView.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
		if (index < self->_shown.count) [channels addObject:self->_shown[index][FDChannelColumn]];
	}];
	return channels;
}

- (void)updateJoinButton
{
	_joinButton.enabled = (_tableView.selectedRowIndexes.count > 0) && _account.online;
}

#pragma mark Actions

- (void)filterChanged:(id)sender
{
	[self refreshShownEntries];
}

- (void)refresh:(id)sender
{
	[_account requestChannelList:nil];
}

- (void)join:(id)sender
{
	ESIRCAccount *account = _account;
	if (!account.online) return;
	for (NSString *channel in [self selectedChannels]) {
		AIChat *chat = [adium.chatController chatWithName:channel identifier:nil onAccount:account chatCreationInfo:@{@"channel": channel}];
		if (chat.isOpen) [adium.interfaceController setActiveChat:chat];
	}
}

- (void)showWindow:(id)sender
{
	[super showWindow:sender];
	if (!_entries.count && !_loading) [_account requestChannelList:nil];
}

- (void)windowWillClose:(NSNotification *)notification
{
	// The list can be large; let it go with the window.
	[_entries removeAllObjects];
	_shown = @[];
	[_tableView reloadData];
}

#pragma mark Table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
	return (NSInteger)_shown.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
	return (row >= 0 && (NSUInteger)row < _shown.count) ? _shown[(NSUInteger)row][column.identifier] : nil;
}

- (void)tableView:(NSTableView *)tableView sortDescriptorsDidChange:(NSArray<NSSortDescriptor *> *)oldDescriptors
{
	[self refreshShownEntries];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
	[self updateJoinButton];
}

- (NSString *)tableView:(NSTableView *)tableView toolTipForCell:(NSCell *)cell rect:(NSRectPointer)rect tableColumn:(NSTableColumn *)column row:(NSInteger)row mouseLocation:(NSPoint)mouseLocation
{
	return (row >= 0 && (NSUInteger)row < _shown.count) ? _shown[(NSUInteger)row][FDTopicColumn] : nil;
}

@end
