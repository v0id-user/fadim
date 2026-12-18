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

#import <Foundation/Foundation.h>

/*!
 * The bytes of a transcript: the file itself, or for a .chatlog bundle the XML file inside it.
 * Returns a retained object, or nil.
 */
NSData *AILogCopyData(NSURL *logURL) NS_RETURNS_RETAINED;

/*!
 * The text of every message in a transcript, joined by spaces, for the search index.
 * Reads transcripts still being written, which have no closing </chat> yet.
 * Returns a retained string, or nil when the transcript has no messages.
 */
NSString *AILogCopyTextContent(NSData *logData) NS_RETURNS_RETAINED;
