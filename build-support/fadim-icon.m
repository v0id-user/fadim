// Draws Fadim's icon: a pearl speech bubble carrying an Aqua gel "#", the channel sign of IRC,
// in the glossy style of the first Mac OS X releases. Everything is drawn from paths, so each
// size is rendered on its own instead of scaled from a large bitmap.
//
//   build-support/fadim-icon <out-dir>
//
// writes <out-dir>/Fadim.iconset (for iconutil), the images of the Fadim dock icon pack, and the
// About box images. `make icon` runs it and puts the results under Resources/.
#import <AppKit/AppKit.h>

typedef NS_ENUM(NSInteger, FDHashTone) { FDHashBlue, FDHashAmber, FDHashSlate };

static NSColor *FDRGB(unsigned hex, CGFloat alpha)
{
	return [NSColor colorWithSRGBRed:((hex >> 16) & 0xFF) / 255.0 green:((hex >> 8) & 0xFF) / 255.0
	                            blue:(hex & 0xFF) / 255.0 alpha:alpha];
}

/// The bubble: a rounded body and a tail toward the lower left, as two subpaths that the
/// nonzero rule joins.
static NSBezierPath *FDBubblePath(void)
{
	NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(104, 286, 816, 600) xRadius:210 yRadius:210];
	[path moveToPoint:NSMakePoint(300, 420)];
	[path curveToPoint:NSMakePoint(150, 128) controlPoint1:NSMakePoint(290, 300) controlPoint2:NSMakePoint(240, 190)];
	[path curveToPoint:NSMakePoint(500, 330) controlPoint1:NSMakePoint(300, 170) controlPoint2:NSMakePoint(420, 230)];
	[path closePath];
	path.windingRule = NSWindingRuleNonZero;
	return path;
}

static const CGFloat FDHashX = 512, FDHashY = 590, FDHashHeight = 430, FDHashWidth = 474, FDHashSlant = 0.2;

/// An upright of the "#": a bar sheared so its top leans right, `side` -1 for the left one.
static NSBezierPath *FDHashUpright(int side, NSRect bar, CGFloat radius, CGFloat spread)
{
	NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:bar xRadius:radius yRadius:radius];
	NSAffineTransform *t = [NSAffineTransform transform];
	[t translateXBy:FDHashX + side * 108 * spread yBy:FDHashY];
	NSAffineTransformStruct shear = t.transformStruct;
	shear.m21 = FDHashSlant;
	t.transformStruct = shear;
	[path transformUsingAffineTransform:t];
	return path;
}

static NSRect FDHashCrossbar(int side, CGFloat thickness, CGFloat spread)
{
	const CGFloat width = FDHashWidth * spread;
	return NSMakeRect(FDHashX - width / 2, FDHashY + side * 96 * spread - thickness / 2, width, thickness);
}

/// The "#": two slanted uprights and two crossbars, joined by the nonzero rule. `spread` moves
/// the bars apart, so small sizes keep an opening in the middle.
static NSBezierPath *FDHashPath(CGFloat thickness, CGFloat spread)
{
	NSBezierPath *path = [NSBezierPath bezierPath];
	const CGFloat radius = thickness * 0.26, height = FDHashHeight * spread;
	for (int side = -1; side <= 1; side += 2) {
		[path appendBezierPath:FDHashUpright(side, NSMakeRect(-thickness / 2, -height / 2, thickness, height), radius, spread)];
		[path appendBezierPath:[NSBezierPath bezierPathWithRoundedRect:FDHashCrossbar(side, thickness, spread) xRadius:radius yRadius:radius]];
	}
	path.windingRule = NSWindingRuleNonZero;
	return path;
}

/// Fills the shape with an outline: the strokes of every subpath first, then the fill over their
/// inner halves, so only the outer edge of the joined shape shows.
static void FDOutlinedFill(NSBezierPath *path, NSColor *outline, CGFloat outlineWidth, NSShadow *shadow, void (^fill)(void))
{
	[NSGraphicsContext saveGraphicsState];
	[shadow set];
	[outline set];
	path.lineWidth = outlineWidth * 2;
	path.lineJoinStyle = NSLineJoinStyleRound;
	[NSGraphicsContext saveGraphicsState];
	[path stroke];
	[path fill];
	[NSGraphicsContext restoreGraphicsState];
	[NSGraphicsContext restoreGraphicsState];

	[NSGraphicsContext saveGraphicsState];
	[path addClip];
	fill();
	[NSGraphicsContext restoreGraphicsState];
}

/// Draws the icon into the current context, in a 1024-unit square, for a bitmap `pixels` wide.
static void FDDrawIcon(CGFloat pixels, FDHashTone tone)
{
	const CGFloat unitsPerPixel = 1024.0 / pixels;
	// Small sizes keep at least a pixel of outline and a thicker "#" so it still reads.
	const CGFloat outline = MAX(9, 1.1 * unitsPerPixel);
	const CGFloat thickness = pixels <= 16 ? 124 : pixels <= 32 ? 108 : pixels <= 64 ? 100 : 90;
	const CGFloat spread = pixels <= 16 ? 1.2 : pixels <= 32 ? 1.14 : pixels <= 64 ? 1.05 : 1;
	// Below 64 pixels a full outline would close the opening of the "#".
	const CGFloat hashOutline = pixels <= 32 ? 0.5 * unitsPerPixel : outline;

	NSBezierPath *bubble = FDBubblePath();
	NSShadow *bubbleShadow = [NSShadow new];
	bubbleShadow.shadowOffset = NSMakeSize(0, -22);
	bubbleShadow.shadowBlurRadius = MAX(36, 1.5 * unitsPerPixel);
	bubbleShadow.shadowColor = [NSColor colorWithWhite:0 alpha:pixels <= 32 ? 0.25 : 0.45];
	NSRect bubbleBounds = bubble.bounds;
	FDOutlinedFill(bubble, FDRGB(0x667A90, 1), outline, bubbleShadow, ^{
		// Pearl white, cooler toward the bottom, with light caught in the lower half.
		NSGradient *body = [[NSGradient alloc] initWithColorsAndLocations:
			FDRGB(0xFFFFFF, 1), 0.0, FDRGB(0xF1F5FA, 1), 0.45, FDRGB(0xC3D1E2, 1), 1.0, nil];
		[body drawInRect:bubbleBounds angle:-90];
		NSGradient *glow = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:0.75]
		                                                 endingColor:[NSColor colorWithWhite:1 alpha:0]];
		[glow drawFromCenter:NSMakePoint(512, 250) radius:0 toCenter:NSMakePoint(512, 250) radius:420 options:0];
	});

	// The gloss across the top of the bubble.
	[NSGraphicsContext saveGraphicsState];
	[bubble addClip];
	NSBezierPath *gloss = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(150, 610, 724, 256) xRadius:170 yRadius:128];
	NSGradient *shine = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:0.95]
	                                                  endingColor:[NSColor colorWithWhite:1 alpha:0.1]];
	[shine drawInBezierPath:gloss angle:-90];
	[NSGraphicsContext restoreGraphicsState];

	// The "#", in gel.
	unsigned top, middle, bottom, edge, light;
	switch (tone) {
		case FDHashBlue:  top = 0x9AD8FF; middle = 0x2E8EF2; bottom = 0x0A4DB5; edge = 0x07367E; light = 0x7FE3FF; break;
		case FDHashAmber: top = 0xFFE08A; middle = 0xF59A1B; bottom = 0xC0520A; edge = 0x7A3305; light = 0xFFD46B; break;
		case FDHashSlate: top = 0xD9DFE6; middle = 0x8C98A6; bottom = 0x5A6573; edge = 0x3A434E; light = 0xC9D3DD; break;
	}
	NSBezierPath *hash = FDHashPath(thickness, spread);
	NSRect hashBounds = hash.bounds;
	NSShadow *hashShadow = [NSShadow new];
	hashShadow.shadowOffset = NSMakeSize(0, -12);
	hashShadow.shadowBlurRadius = MAX(16, unitsPerPixel);
	hashShadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
	FDOutlinedFill(hash, FDRGB(edge, 1), hashOutline, hashShadow, ^{
		NSGradient *gel = [[NSGradient alloc] initWithColorsAndLocations:
			FDRGB(top, 1), 0.0, FDRGB(middle, 1), 0.55, FDRGB(bottom, 1), 1.0, nil];
		[gel drawInRect:hashBounds angle:-90];
		// Light passing through the gel brightens its lower edge.
		NSGradient *caustic = [[NSGradient alloc] initWithStartingColor:FDRGB(light, 0.85) endingColor:FDRGB(light, 0)];
		[caustic drawFromCenter:NSMakePoint(512, hashBounds.origin.y) radius:0
		               toCenter:NSMakePoint(512, hashBounds.origin.y) radius:260 options:0];
		// Light from above: a bright band along the top of each crossbar, and a fainter one down
		// the left of each upright.
		NSGradient *band = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:0.92]
		                                                 endingColor:[NSColor colorWithWhite:1 alpha:0.28]];
		for (int side = -1; side <= 1; side += 2) {
			NSRect bar = FDHashCrossbar(side, thickness, spread);
			NSRect lit = NSMakeRect(bar.origin.x + thickness * 0.2, NSMaxY(bar) - thickness * 0.1 - thickness * 0.42,
			                        bar.size.width - thickness * 0.4, thickness * 0.42);
			[band drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:lit xRadius:thickness * 0.21 yRadius:thickness * 0.21] angle:-90];
			NSRect stripe = NSMakeRect(-thickness * 0.36, -FDHashHeight * spread / 2 + thickness * 0.18, thickness * 0.24,
			                           FDHashHeight * spread - thickness * 0.36);
			NSGradient *edgeLight = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:0.55]
			                                                      endingColor:[NSColor colorWithWhite:1 alpha:0.05]];
			[edgeLight drawInBezierPath:FDHashUpright(side, stripe, thickness * 0.12, spread) angle:-90];
		}
	});
}

/// Renders a PNG `pixels` wide whose image is `points` wide, so a 2x file opens at its 1x size.
static BOOL FDWritePNG(NSString *path, NSInteger pixels, CGFloat points, FDHashTone tone, CGFloat alpha)
{
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:pixels pixelsHigh:pixels
	                                                             bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
	                                                            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
	rep = [rep bitmapImageRepByRetaggingWithColorSpace:[NSColorSpace sRGBColorSpace]];
	NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
	[NSGraphicsContext saveGraphicsState];
	NSGraphicsContext.currentContext = context;
	context.imageInterpolation = NSImageInterpolationHigh;
	CGContextRef cg = context.CGContext;
	CGContextClearRect(cg, CGRectMake(0, 0, pixels, pixels));
	CGContextScaleCTM(cg, pixels / 1024.0, pixels / 1024.0);
	// A translucent state fades the drawing as a whole, not each layer of it.
	if (alpha < 1) {
		CGContextSetAlpha(cg, alpha);
		CGContextBeginTransparencyLayer(cg, NULL);
	}
	FDDrawIcon(pixels, tone);
	if (alpha < 1) CGContextEndTransparencyLayer(cg);
	[context flushGraphics];
	[NSGraphicsContext restoreGraphicsState];
	rep.size = NSMakeSize(points, points);
	NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
	return [png writeToFile:path atomically:YES];
}

int main(int argc, const char *argv[])
{
	@autoreleasepool {
		if (argc != 2) {
			fprintf(stderr, "usage: fadim-icon <out-dir>\n");
			return 2;
		}
		NSString *out = [NSString stringWithUTF8String:argv[1]];
		NSFileManager *files = NSFileManager.defaultManager;
		NSString *iconset = [out stringByAppendingPathComponent:@"Fadim.iconset"];
		NSString *pack = [out stringByAppendingPathComponent:@"Fadim.AdiumIcon"];
		for (NSString *dir in @[iconset, pack]) {
			if (![files createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]) return 1;
		}
		BOOL ok = YES;
		// The application icon, every size the iconset format holds.
		for (NSNumber *size in @[@16, @32, @128, @256, @512]) {
			NSInteger s = size.integerValue;
			ok &= FDWritePNG([iconset stringByAppendingFormat:@"/icon_%ldx%ld.png", (long)s, (long)s], s, s, FDHashBlue, 1);
			ok &= FDWritePNG([iconset stringByAppendingFormat:@"/icon_%ldx%ld@2x.png", (long)s, (long)s], s * 2, s, FDHashBlue, 1);
		}
		// The dock icon pack: 128-point states drawn at 256 pixels for Retina docks. The shared
		// status overlays are 128 points, and the dock composites each state at its point size.
		struct { NSString *name; FDHashTone tone; CGFloat alpha; } states[] = {
			{@"Awake.png", FDHashBlue, 1}, {@"Asleep.png", FDHashSlate, 1}, {@"Flap.png", FDHashAmber, 1},
			{@"Invisible.png", FDHashBlue, 0.45}, {@"InvisibleFlap.png", FDHashAmber, 0.45},
		};
		for (size_t i = 0; i < sizeof(states) / sizeof(states[0]); i++) {
			ok &= FDWritePNG([pack stringByAppendingPathComponent:states[i].name], 256, 128, states[i].tone, states[i].alpha);
		}
		ok &= FDWritePNG([pack stringByAppendingPathComponent:@"ApplicationIcon.png"], 512, 256, FDHashBlue, 1);
		// The About box shows the icon at 192 points and the alert tone while it is pressed.
		ok &= FDWritePNG([out stringByAppendingPathComponent:@"Awake_192.png"], 192, 192, FDHashBlue, 1);
		ok &= FDWritePNG([out stringByAppendingPathComponent:@"Awake_192@2x.png"], 384, 192, FDHashBlue, 1);
		ok &= FDWritePNG([out stringByAppendingPathComponent:@"Flap_192.png"], 192, 192, FDHashAmber, 1);
		ok &= FDWritePNG([out stringByAppendingPathComponent:@"Flap_192@2x.png"], 384, 192, FDHashAmber, 1);
		return ok ? 0 : 1;
	}
}
