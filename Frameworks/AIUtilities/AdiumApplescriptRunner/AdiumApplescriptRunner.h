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

/*!
 * @brief Runs AppleScripts outside Fadim's process, one /usr/bin/osascript per script
 *
 * A script that hangs or crashes cannot take Fadim with it, and nothing is shared with other apps.
 */
@interface AdiumApplescriptRunner : NSObject

/*!
 * @brief Run the script at path, calling function with arguments (strings), or its run handler when function is nil
 *
 * When it finishes, target receives selector (applescriptDidRun:resultString:) on the main thread with userInfo and
 * the script's result as a string, or nil if the script failed.
 */
- (void)runApplescriptAtPath:(NSString *)path
					function:(NSString *)function
				   arguments:(NSArray *)arguments
			 notifyingTarget:(id)target
					selector:(SEL)selector
					userInfo:(id)userInfo;
@end
