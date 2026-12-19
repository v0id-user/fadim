#import "FDTest.h"
#import "FDIRCSTS.h"

FD_TEST(advertisementsAreReadForTheirConnection)
{
	FDIRCSTSAdvertisement *plain = [FDIRCSTSAdvertisement advertisementWithValue:@"port=6697,duration=300,preload" secure:NO];
	FDExpectEqual(plain.port, 6697);
	FDIRCSTSAdvertisement *secure = [FDIRCSTSAdvertisement advertisementWithValue:@"duration=2592000,port=6697,future=1" secure:YES];
	FDExpectEqual(secure.duration, 2592000);
	FDExpectEqual([FDIRCSTSAdvertisement advertisementWithValue:@"duration=0" secure:YES].duration, 0);
	// Each kind of connection needs its own part, and a valid one.
	FDExpect([FDIRCSTSAdvertisement advertisementWithValue:@"duration=300" secure:NO] == nil);
	FDExpect([FDIRCSTSAdvertisement advertisementWithValue:@"port=6697" secure:YES] == nil);
	FDExpect([FDIRCSTSAdvertisement advertisementWithValue:@"port=0" secure:NO] == nil);
	FDExpect([FDIRCSTSAdvertisement advertisementWithValue:@"port=70000" secure:NO] == nil);
	FDExpect([FDIRCSTSAdvertisement advertisementWithValue:@"port=66x" secure:NO] == nil);
	FDExpect([FDIRCSTSAdvertisement advertisementWithValue:@"duration=-5" secure:YES] == nil);
	FDExpect([FDIRCSTSAdvertisement advertisementWithValue:@"" secure:NO] == nil);
}

FD_TEST(policiesLastTheirDurationAndEndAtZero)
{
	__block NSDictionary *saved = nil;
	FDIRCSTSPolicyStore *store = [[FDIRCSTSPolicyStore alloc] initWithPolicies:nil save:^(NSDictionary *policies) { saved = policies; }];
	FDExpectEqual([store securePortForHost:@"irc.example.net"], 0);
	[store setPolicyForHost:@"IRC.Example.net" port:6697 duration:3600];
	FDExpectEqual([store securePortForHost:@"irc.example.NET"], 6697);
	FDExpectEqual(saved.count, 1);

	// Saved and read back, as on the next launch.
	FDIRCSTSPolicyStore *relaunched = [[FDIRCSTSPolicyStore alloc] initWithPolicies:saved save:nil];
	FDExpectEqual([relaunched securePortForHost:@"irc.example.net"], 6697);

	[store setPolicyForHost:@"irc.example.net" port:6697 duration:0];
	FDExpectEqual([store securePortForHost:@"irc.example.net"], 0);
	FDExpectEqual(saved.count, 0);

	// An expired policy is gone; a damaged one is not read.
	NSDictionary *old = @{@"irc.example.net": @{@"port": @6697, @"expires": [NSDate dateWithTimeIntervalSinceNow:-1]},
	                      @"other.example.net": @{@"port": @"6697", @"expires": @"soon"}};
	FDIRCSTSPolicyStore *expired = [[FDIRCSTSPolicyStore alloc] initWithPolicies:old save:nil];
	FDExpectEqual([expired securePortForHost:@"irc.example.net"], 0);
	FDExpectEqual([expired securePortForHost:@"other.example.net"], 0);
}
