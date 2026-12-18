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

#import "AIHotKeyRecorderField.h"
#import "SGKeyCombo.h"
#import <Carbon/Carbon.h>

static NSUInteger carbonModifiersFromCocoa(NSEventModifierFlags flags)
{
	NSUInteger carbon = 0;
	if (flags & NSEventModifierFlagCommand) carbon |= cmdKey;
	if (flags & NSEventModifierFlagShift) carbon |= shiftKey;
	if (flags & NSEventModifierFlagOption) carbon |= optionKey;
	if (flags & NSEventModifierFlagControl) carbon |= controlKey;
	return carbon;
}

@implementation AIHotKeyRecorderField

@synthesize keyCombo, delegate;

- (void)dealloc
{
	[keyCombo release];
	[super dealloc];
}

- (BOOL)acceptsFirstResponder { return self.isEnabled; }
- (BOOL)canBecomeKeyView { return self.isEnabled; }
- (BOOL)isFlipped { return YES; }

- (void)setKeyCombo:(SGKeyCombo *)combo
{
	if (combo != keyCombo) {
		[keyCombo release];
		keyCombo = [combo retain];
	}
	[self setNeedsDisplay:YES];
}

- (NSString *)displayString
{
	if (recording) return AILocalizedString(@"Type shortcut", "Shown in the hot key field while it waits for a key combination");
	if (!keyCombo || [keyCombo isClearCombo]) return AILocalizedString(@"Click to record shortcut", "Hot key field with no key combination set");
	return [keyCombo description];
}

- (void)drawRect:(NSRect)dirtyRect
{
	NSRect bounds = NSInsetRect(self.bounds, 0.5, 0.5);
	CGFloat radius = NSHeight(bounds) / 2.0;
	NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:radius yRadius:radius];

	// The grey style of ShortcutRecorder: a light gradient, blue while recording.
	NSGradient *fill = recording
		? [[NSGradient alloc] initWithStartingColor:[NSColor colorWithCalibratedRed:0.82 green:0.89 blue:0.98 alpha:1.0]
										endingColor:[NSColor colorWithCalibratedRed:0.70 green:0.80 blue:0.95 alpha:1.0]]
		: [[NSGradient alloc] initWithStartingColor:[NSColor colorWithCalibratedWhite:0.98 alpha:1.0]
										endingColor:[NSColor colorWithCalibratedWhite:0.86 alpha:1.0]];
	[fill drawInBezierPath:outline angle:90];
	[fill release];
	[[NSColor colorWithCalibratedWhite:(self.isEnabled ? 0.55 : 0.75) alpha:1.0] set];
	[outline stroke];

	NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
	style.alignment = NSTextAlignmentCenter;
	style.lineBreakMode = NSLineBreakByTruncatingTail;
	BOOL placeholder = recording || !keyCombo || [keyCombo isClearCombo];
	NSDictionary *attributes = @{
		NSFontAttributeName: [NSFont systemFontOfSize:[NSFont smallSystemFontSize]],
		NSForegroundColorAttributeName: (!self.isEnabled ? [NSColor disabledControlTextColor]
										 : placeholder ? [NSColor colorWithCalibratedWhite:0.4 alpha:1.0]
										 : [NSColor controlTextColor]),
		NSParagraphStyleAttributeName: style
	};
	NSString *string = [self displayString];
	NSSize size = [string sizeWithAttributes:attributes];
	NSRect textRect = NSMakeRect(NSMinX(bounds) + radius / 2, NSMidY(bounds) - size.height / 2,
								 NSWidth(bounds) - radius, size.height);
	[string drawInRect:textRect withAttributes:attributes];

	if ([[self window] firstResponder] == self && [[self window] isKeyWindow]) {
		[NSGraphicsContext saveGraphicsState];
		NSSetFocusRingStyle(NSFocusRingOnly);
		[outline fill];
		[NSGraphicsContext restoreGraphicsState];
	}
}

- (void)mouseDown:(NSEvent *)event
{
	if (!self.isEnabled) return;
	[[self window] makeFirstResponder:self];
	recording = !recording;
	[self setNeedsDisplay:YES];
}

- (BOOL)resignFirstResponder
{
	recording = NO;
	[self setNeedsDisplay:YES];
	return YES;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
	// While recording, combinations with Command reach us here before the menus take them.
	if (recording && [[self window] firstResponder] == self) {
		[self keyDown:event];
		return YES;
	}
	return [super performKeyEquivalent:event];
}

- (void)finishWithCombo:(SGKeyCombo *)combo
{
	recording = NO;
	self.keyCombo = combo;
	[delegate hotKeyRecorderField:self didChangeKeyCombo:combo];
}

- (void)keyDown:(NSEvent *)event
{
	if (!recording) {
		if (event.keyCode == kVK_Space || event.keyCode == kVK_Return) {
			recording = YES;
			[self setNeedsDisplay:YES];
		} else {
			[super keyDown:event];
		}
		return;
	}

	NSUInteger modifiers = carbonModifiersFromCocoa(event.modifierFlags);
	if (modifiers == 0 && event.keyCode == kVK_Escape) {
		recording = NO;
		[self setNeedsDisplay:YES];
		return;
	}
	if (modifiers == 0 && (event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete)) {
		[self finishWithCombo:[SGKeyCombo clearKeyCombo]];
		return;
	}
	// A global shortcut without Command, Option or Control would swallow ordinary typing.
	if (!(modifiers & (cmdKey | optionKey | controlKey))) {
		NSBeep();
		return;
	}
	[self finishWithCombo:[SGKeyCombo keyComboWithKeyCode:event.keyCode modifiers:modifiers]];
}

@end
