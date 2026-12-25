#import <AppKit/AppKit.h>
#import <Metal/Metal.h>

static void label(NSString *text, NSFont *font, NSColor *ink, CGFloat x, CGFloat y, CGFloat anchor) {
    NSDictionary *style = @{NSFontAttributeName: font, NSForegroundColorAttributeName: ink};
    NSSize size = [text sizeWithAttributes:style];
    [text drawAtPoint:NSMakePoint(x - anchor * size.width, y - 0.5 * size.height) withAttributes:style];
}

static void plate(CGContextRef c, CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat cut) {
    CGPoint points[] = {{x,y}, {x+w,y}, {x+w,y+h-cut}, {x+w-cut,y+h}, {x,y+h}};
    CGContextSetRGBFillColor(c, 0.014, 0.091, 0.123, 0.80);
    CGContextAddLines(c, points, 5);
    CGContextFillPath(c);
}

static void drawHUD(CGContextRef c) {
    NSColor *white = [NSColor colorWithSRGBRed:0.96 green:1 blue:1 alpha:1];
    NSColor *mint = [NSColor colorWithSRGBRed:0.55 green:1 blue:0.78 alpha:1];
    NSFont *small = [NSFont monospacedSystemFontOfSize:16 weight:NSFontWeightSemibold];
    NSFont *heading = [NSFont monospacedSystemFontOfSize:23 weight:NSFontWeightBold];

    plate(c, 65, 55, 320, 104, 20);
    CGContextSetFillColorWithColor(c, mint.CGColor);
    CGPoint crest[] = {{83,83}, {110,92}, {139,77}, {121,103}, {113,98}, {105,104}};
    CGPoint tail[] = {{101,107}, {113,101}, {122,107}, {113,121}};
    CGContextAddLines(c, crest, 6);
    CGContextFillPath(c);
    CGContextAddLines(c, tail, 4);
    CGContextFillPath(c);
    label(@"GATE 03 / 08", [NSFont monospacedSystemFontOfSize:27 weight:NSFontWeightBold],
          white, 157, 86, 0);
    label(@"Kestrel Pass", [NSFont systemFontOfSize:19 weight:NSFontWeightMedium], mint, 158, 115, 0);
    for (int i = 0; i < 8; i++) {
        CGContextSetFillColorWithColor(c, i < 3 ? mint.CGColor : [white colorWithAlphaComponent:0.27].CGColor);
        CGContextFillRect(c, CGRectMake(84 + i * 35, 139, 30, 4));
    }

    plate(c, 680, 55, 560, 56, 0);
    for (int d = 43; d <= 105; d++) {
        CGFloat x = 960 + (d - 74) * 8;
        BOOL major = d % 15 == 0;
        CGContextSetRGBFillColor(c, 1, 1, 1, d % 5 == 0 ? 0.96 : 0.5);
        CGContextFillRect(c, CGRectMake(x, 64, major ? 2 : 1, major ? 14 : d % 5 == 0 ? 10 : 6));
        if (major && d != 75)
            label([NSString stringWithFormat:@"%03d", d], small, white, x, 94, 0.5);
    }
    CGContextSetFillColorWithColor(c, mint.CGColor);
    CGPoint triangle[] = {{951,55}, {969,55}, {960,70}};
    CGContextAddLines(c, triangle, 3);
    CGContextFillPath(c);
    label(@"074°", heading, mint, 960, 93, 0.5);

    CGContextSetShadowWithColor(c, CGSizeZero, 4, NSColor.blackColor.CGColor);
    CGContextSetStrokeColorWithColor(c, white.CGColor);
    CGContextSetLineWidth(c, 2);
    CGContextStrokeEllipseInRect(c, CGRectMake(954, 534, 12, 12));
    for (int side = -1; side <= 1; side += 2) {
        CGPoint wing[] = {{960+54*side,540}, {960+25*side,540}, {960+17*side,548}};
        CGContextAddLines(c, wing, 3);
        CGContextStrokePath(c);
    }
    CGContextSetShadowWithColor(c, CGSizeZero, 0, NULL);

    for (int i = 0; i < 2; i++) {
        CGFloat x = i ? 1611 : 65;
        plate(c, x, 925, 244, 100, 16);
        label(i ? @"ALTITUDE" : @"AIRSPEED", small, mint, x+19, 948, 0);
        label(i ? @"0860" : @"142", [NSFont monospacedDigitSystemFontOfSize:49 weight:NSFontWeightSemibold],
              white, x+17, 986, 0);
        label(i ? @"m" : @"km/h", [NSFont systemFontOfSize:21 weight:NSFontWeightMedium],
              white, x+(i ? 150 : 120), 997, 0);
        for (int tick = 0; tick < 11; tick++) {
            CGContextSetFillColorWithColor(c, tick == 5 ? mint.CGColor : [white colorWithAlphaComponent:0.65].CGColor);
            int length = tick == 5 ? 23 : tick % 5 == 0 ? 16 : 8;
            CGContextFillRect(c, CGRectMake(x+221-length, 942+tick*6, length, tick == 5 ? 3 : 1));
        }
    }
}

id<MTLTexture> makeHUD(id<MTLDevice> device, NSUInteger width, NSUInteger height) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
                                          kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGColorSpaceRelease(space);
    CGContextTranslateCTM(c, 0, height);
    CGContextScaleCTM(c, width / 1920.0, height / -1080.0);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:YES];
    drawHUD(c);
    [NSGraphicsContext restoreGraphicsState];

    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                       width:width height:height mipmapped:NO];
    descriptor.storageMode = MTLStorageModeShared;
    descriptor.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
    [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0
                 withBytes:CGBitmapContextGetData(c) bytesPerRow:width * 4];
    CGContextRelease(c);
    return texture;
}
