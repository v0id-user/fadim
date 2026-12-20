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

#import <Cocoa/Cocoa.h>

@class SGKeyCombo, AIHotKeyRecorderField;

@protocol AIHotKeyRecorderFieldDelegate <NSObject>
- (void)hotKeyRecorderField:(AIHotKeyRecorderField *)field didChangeKeyCombo:(SGKeyCombo *)keyCombo;
@end

/*!
 * The field in General preferences that records the global key combination
 * bringing Fadim to the front. It stands where Adium used the ShortcutRecorder
 * framework, and looks the same: a grey rounded field showing the combination.
 *
 * Click it, then press a combination with at least one of Command, Option or
 * Control. Escape cancels; Delete clears the combination.
 */
@interface AIHotKeyRecorderField : NSControl {
	SGKeyCombo	*keyCombo;
	BOOL		recording;
	id <AIHotKeyRecorderFieldDelegate> delegate;
}

@property (nonatomic, retain) SGKeyCombo *keyCombo;
@property (nonatomic, assign) id <AIHotKeyRecorderFieldDelegate> delegate;

@end
