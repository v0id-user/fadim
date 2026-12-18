/*
 * Fadim is distributed under the GNU General Public License, version 2 or later.
 * See the COPYING file included with this source distribution.
 */

#import "ESIRCServicePlugin.h"
#import "ESIRCService.h"

@implementation ESIRCServicePlugin {
	ESIRCService *_service;
}

- (void)installPlugin
{
	// AIService registers itself with the account controller when it is created.
	_service = [[ESIRCService alloc] init];
}

- (void)uninstallPlugin
{
}

@end
