// ColorOSIcons v0.8.2
// SpringBoard, iOS 15-17, rootless.
//
// Every icon (stock apps, Telegram, VK, Sileo ...) is recolored like iOS 18 "dark / light" icons:
//    dark mode  -> flat background removed, glyph placed on a dark tile
//    light mode -> flat background removed, glyph placed on a light tile
//
// Settings (Settings.app -> ColorOSIcons), domain com.coloros.icons:
//   style (auto|light|dark), enabled, restyleOthers (recolor on/off), glyphScale
//
// NOTE: -[SBApplicationIcon generateIconImageWithInfo:] must exist on your iOS version.
// If icons do not change, send the log (see README).

#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <execinfo.h>
#import <signal.h>
#import <fcntl.h>
#import <unistd.h>

typedef struct {
    CGSize size;
    CGFloat scale;
    CGFloat continuousCornerRadius;
} SBIconImageInfo;

@interface SBApplicationIcon : NSObject
- (NSString *)applicationBundleID;
- (NSString *)leafIdentifier;
@end

@interface SBIconView : UIView
- (id)icon;
@end

// SBIconView has no public iconImageView accessor on iOS 15: read the ivar, or find the subview.
static UIView *COIImg(UIView *iv) {
    if (!iv) return nil;
    @try {
        if ([iv respondsToSelector:NSSelectorFromString(@"iconImageView")]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(iv, NSSelectorFromString(@"iconImageView"));
            if ([v isKindOfClass:[UIView class]]) return v;
        }
    } @catch (NSException *e) {}
    for (NSString *k in @[@"_iconImageView", @"iconImageView"]) {
        id v = nil;
        @try { v = [iv valueForKey:k]; } @catch (NSException *e) { v = nil; }
        if ([v isKindOfClass:[UIView class]]) return v;
    }
    Class ic = NSClassFromString(@"SBIconImageView");
    for (UIView *s in iv.subviews)
        if ((ic && [s isKindOfClass:ic]) || [NSStringFromClass([s class]) containsString:@"IconImageView"]) return s;
    return nil;
}

typedef struct { unsigned short columns; unsigned short rows; } SBHIconGridSize;
typedef struct { SBHIconGridSize sizes[5]; } SBHIconGridSizeClassSizes;   // default, small, medium, large, extraLarge
typedef struct { unsigned int areas[5]; } SBHIconGridSizeClassAreas;

static void RefreshIconViews(UIView *root);
#define COI_BIGTAG 0xC0106
static NSUInteger COIClassOfIcon(id icon);

@interface SpringBoard : UIApplication
- (void)_relaunchSpringBoardNow;
@end

static NSString *const kDomain = @"com.coloros.icons";

static BOOL gEnabled = YES, gRestyleOthers = YES;
static NSString *gStyle = @"auto";
static CGFloat gGlyphScale = 1.0;
static CGFloat gIconScale = 1.0;
static BOOL gQuickPanel = YES;
static BOOL gFolderLaunch = YES;
static BOOL gResizeEnabled = YES;   // pref
static BOOL gResizeActive = NO;     // pref && crash guard not tripped
static BOOL gGuardTripped = NO;
static BOOL gEditing = NO;
static BOOL gOverlay = NO;                  // resize mode "overlay": own layout, grid classes untouched
static NSString *gResizeMode = @"overlay";
static NSUInteger gBaseBit = 0;
static NSString *const kMarker = @"/var/mobile/Library/ColorOSIcons/.starting";
static NSString *const kDisabled = @"/var/mobile/Library/ColorOSIcons/.disabled";
static inline BOOL CustomClass(NSUInteger c) { return gResizeActive && c >= 2 && c <= 4; }
static BOOL gHookInstalled = NO;
static int gCalls = 0;
static NSMutableArray<NSString *> *gCallLog = nil;
static NSString *const kDebugDir = @"/var/mobile/Library/ColorOSIcons";
static const char *volatile gStep = "start";   // last feature entered, written into crash.txt
#define STEP(s) (gStep = (s))

// ---------- diagnostics: everything goes to /var/mobile/Library/ColorOSIcons/ (see "Collect report" in settings)
static NSMutableArray<NSString *> *gDiag = nil;
static dispatch_queue_t gDiagQ = NULL;
static BOOL gDiagDirty = NO;
static CFAbsoluteTime gDiagT0 = 0;

static void COIDiagFlushLocked(void) {
    gDiagDirty = NO;
    NSString *s = [gDiag componentsJoinedByString:@"\n"];
    [[NSFileManager defaultManager] createDirectoryAtPath:kDebugDir withIntermediateDirectories:YES attributes:nil error:nil];
    [[s stringByAppendingString:@"\n"] writeToFile:[kDebugDir stringByAppendingString:@"/diag.txt"]
                                        atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void COIDiagFlush(void) {
    if (!gDiagQ) return;
    dispatch_sync(gDiagQ, ^{ COIDiagFlushLocked(); });
}

static void COIDiag(NSString *line) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gDiag = [NSMutableArray array];
        gDiagQ = dispatch_queue_create("coi.diag", DISPATCH_QUEUE_SERIAL);
        gDiagT0 = CFAbsoluteTimeGetCurrent();
    });
    double dt = CFAbsoluteTimeGetCurrent() - gDiagT0;
    NSString *l = [NSString stringWithFormat:@"[%8.2f] %@", dt, line];
    dispatch_async(gDiagQ, ^{
        [gDiag addObject:l];
        if (gDiag.count > 2500) [gDiag removeObjectsInRange:NSMakeRange(0, 800)];
        if (!gDiagDirty) {
            gDiagDirty = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), gDiagQ, ^{ COIDiagFlushLocked(); });
        }
    });
}

static void Note(NSString *bid, NSString *what) {
    @synchronized ([NSObject class]) {
        if (!gCallLog) gCallLog = [NSMutableArray array];
        if (gCallLog.count < 40) [gCallLog addObject:[NSString stringWithFormat:@"%@ -> %@", bid, what]];
    }
    if (![bid hasPrefix:@"unmasked"] && ![bid hasPrefix:@"iconImage"] && ![bid hasPrefix:@"generate"])
        COIDiag([NSString stringWithFormat:@"note %@ -> %@", bid, what]);
}


static void loadPrefs(void) {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kDomain];
    id v;
    gEnabled       = (v = [d objectForKey:@"enabled"])       ? [v boolValue] : YES;
    gRestyleOthers = (v = [d objectForKey:@"restyleOthers"]) ? [v boolValue] : YES;
    gGlyphScale    = (v = [d objectForKey:@"glyphScale"])    ? [v doubleValue] : 1.0;
    gIconScale     = (v = [d objectForKey:@"iconScale"])    ? [v doubleValue] : 1.0;
    if (gIconScale < 0.6 || gIconScale > 1.4) gIconScale = 1.0;
    gQuickPanel    = (v = [d objectForKey:@"quickPanel"])    ? [v boolValue] : YES;
    gFolderLaunch  = (v = [d objectForKey:@"folderQuickLaunch"]) ? [v boolValue] : YES;
    gResizeEnabled = (v = [d objectForKey:@"resizeEnabled"])     ? [v boolValue] : YES;
    NSString *rm = [d stringForKey:@"resizeMode"];
    gResizeMode = rm.length ? rm : @"overlay";
    NSString *s = [d stringForKey:@"style"];
    gStyle = s.length ? s : @"auto";
    if (gGlyphScale < 0.5 || gGlyphScale > 1.4) gGlyphScale = 1.0;
}

static BOOL IsDark(void) {
    if ([gStyle isEqualToString:@"dark"]) return YES;
    if ([gStyle isEqualToString:@"light"]) return NO;
    return [UIScreen mainScreen].traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
}

#pragma mark - drawing helpers

// Apple-style continuous-corner icon shape (superellipse, n = 5) - matches the system mask,
// a plain rounded rect looked "crooked" at the edges next to it.
static CGPathRef CreateIconPath(CGSize size, CGFloat hintRadius) {
    CGMutablePathRef path = CGPathCreateMutable();
    const int N = 360;
    const CGFloat n = 5.0;
    // Wide / tall icons keep the corners of a normal icon: build the square shape, then stretch it by
    // moving the far half (so the corners stay round instead of turning into an oval).
    CGFloat sd = MIN(size.width, size.height);
    CGFloat a = sd / 2, b = sd / 2;
    CGFloat extraX = size.width - sd, extraY = size.height - sd;
    for (int i = 0; i <= N; i++) {
        CGFloat t = 2 * M_PI * i / N;
        CGFloat c = cos(t), s = sin(t);
        CGFloat x = a + a * copysign(pow(fabs(c), 2.0 / n), c);
        CGFloat y = b + b * copysign(pow(fabs(s), 2.0 / n), s);
        if (x > a + 0.01) x += extraX;
        if (y > b + 0.01) y += extraY;
        if (i == 0) CGPathMoveToPoint(path, NULL, x, y); else CGPathAddLineToPoint(path, NULL, x, y);
    }
    CGPathCloseSubpath(path);
    return path;
}

// Never render below the screen's native scale (this was the cause of blurry icons).
static CGFloat RenderScale(SBIconImageInfo info) {
    return MAX(info.scale > 0 ? info.scale : 0, [UIScreen mainScreen].scale);
}

static UIGraphicsImageRenderer *Renderer(SBIconImageInfo info) {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = RenderScale(info);
    f.opaque = NO;
    return [[UIGraphicsImageRenderer alloc] initWithSize:info.size format:f];
}

typedef struct { uint8_t r, g, b, a; } Px;

static inline CGFloat Lum(CGFloat r, CGFloat g, CGFloat b) { return (0.299 * r + 0.587 * g + 0.114 * b) / 255.0; }
static inline CGFloat Sat(CGFloat r, CGFloat g, CGFloat b) {
    CGFloat mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
    return mx <= 0 ? 0 : (mx - mn) / mx;
}

// Recolor an icon. Returns nil if the icon should stay as is.
// Works at 2x the output resolution and downsamples with high quality (smooth edges),
// and models a vertical gradient background (many icons are not flat).
static UIImage *Restyle(UIImage *orig, SBIconImageInfo info, BOOL dark, BOOL clip) {
    if (!orig.CGImage) return nil;
    CGFloat sc = RenderScale(info);
    size_t outW = (size_t)ceil(info.size.width * sc), outH = (size_t)ceil(info.size.height * sc);
    if (outW < 16 || outH < 16) return nil;
    size_t W = outW * 2, H = outH * 2;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef bc = CGBitmapContextCreate(NULL, W, H, 8, W * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!bc) return nil;
    CGContextSetInterpolationQuality(bc, kCGInterpolationHigh);
    CGContextDrawImage(bc, CGRectMake(0, 0, W, H), orig.CGImage);
    Px *px = (Px *)CGBitmapContextGetData(bc);
    if (!px) { CGContextRelease(bc); return nil; }

    // 1. Background model: top color -> bottom color (linear), from edge samples that are opaque.
    size_t in = MAX((size_t)4, W / 40);
    size_t xs3[3] = { W / 4, W / 2, 3 * W / 4 }, ys3[3] = { H / 4, H / 2, 3 * H / 4 };
    Px tp[3], bp[3]; int nt = 0, nb = 0;
    for (int i = 0; i < 3; i++) {
        Px p = px[in * W + xs3[i]];            if (p.a >= 250) tp[nt++] = p;
        Px q = px[(H - 1 - in) * W + xs3[i]];  if (q.a >= 250) bp[nb++] = q;
    }
    if (nt < 2 || nb < 2) { CGContextRelease(bc); return nil; }
    CGFloat tr = 0, tg = 0, tb = 0, br = 0, bg = 0, bb = 0;
    for (int i = 0; i < nt; i++) { tr += tp[i].r; tg += tp[i].g; tb += tp[i].b; }
    for (int i = 0; i < nb; i++) { br += bp[i].r; bg += bp[i].g; bb += bp[i].b; }
    tr /= nt; tg /= nt; tb /= nt; br /= nb; bg /= nb; bb /= nb;

    CGFloat maxDev = 0;
    for (int i = 0; i < nt; i++) {
        CGFloat dr = tp[i].r - tr, dg = tp[i].g - tg, db = tp[i].b - tb;
        maxDev = MAX(maxDev, sqrt(dr * dr + dg * dg + db * db));
    }
    for (int i = 0; i < nb; i++) {
        CGFloat dr = bp[i].r - br, dg = bp[i].g - bg, db = bp[i].b - bb;
        maxDev = MAX(maxDev, sqrt(dr * dr + dg * dg + db * db));
    }
    for (int i = 0; i < 3; i++) {
        CGFloat t = (CGFloat)ys3[i] / (H - 1);
        CGFloat er = tr + (br - tr) * t, eg = tg + (bg - tg) * t, eb = tb + (bb - tb) * t;
        size_t xs2[2] = { in, W - 1 - in };
        for (int k = 0; k < 2; k++) {
            Px p = px[ys3[i] * W + xs2[k]];
            if (p.a < 250) continue;
            CGFloat dr = p.r - er, dg = p.g - eg, db = p.b - eb;
            maxDev = MAX(maxDev, sqrt(dr * dr + dg * dg + db * db));
        }
    }
    CGFloat ar = (tr + br) / 2, ag = (tg + bg) / 2, ab = (tb + bb) / 2;
    CGFloat bgLum = Lum(ar, ag, ab), bgSat = Sat(ar, ag, ab);

    // Photo / complex art -> keep. Icon already matches the target style -> keep.
    if (maxDev > 34) { CGContextRelease(bc); return nil; }
    if (dark && bgLum < 0.22) { CGContextRelease(bc); return nil; }
    if (!dark && bgLum > 0.88) { CGContextRelease(bc); return nil; }

    // White-ish glyphs take the background color (blue plane on Telegram, dark glyph on a light tile).
    BOOL tintWhiteGlyph = (bgSat > 0.30 && bgLum < 0.88) || (!dark && bgLum < 0.5);

    // 2. Key out the background; recolor white glyphs.
    for (size_t y = 0; y < H; y++) {
        CGFloat t = (CGFloat)y / (H - 1);
        CGFloat er = tr + (br - tr) * t, eg = tg + (bg - tg) * t, eb = tb + (bb - tb) * t;
        for (size_t x = 0; x < W; x++) {
            size_t i = y * W + x;
            Px p = px[i];
            if (p.a == 0) continue;
            CGFloat r = p.r, g = p.g, b = p.b;
            if (p.a < 255) { r = r * 255.0 / p.a; g = g * 255.0 / p.a; b = b * 255.0 / p.a; }
            CGFloat dr = r - er, dg = g - eg, db = b - eb;
            CGFloat d = sqrt(dr * dr + dg * dg + db * db);
            CGFloat k = (d - 18.0) / (64.0 - 18.0);
            k = k < 0 ? 0 : (k > 1 ? 1 : k);
            CGFloat a = k * k * (3 - 2 * k) * (p.a / 255.0);
            if (tintWhiteGlyph && Lum(r, g, b) > 0.80 && Sat(r, g, b) < 0.22) { r = ar; g = ag; b = ab; }
            if (dark && Lum(r, g, b) < 0.25) { r = MIN(255, r + 120); g = MIN(255, g + 120); b = MIN(255, b + 120); }
            px[i].r = (uint8_t)(r * a); px[i].g = (uint8_t)(g * a); px[i].b = (uint8_t)(b * a); px[i].a = (uint8_t)(a * 255);
        }
    }
    CGImageRef glyph = CGBitmapContextCreateImage(bc);
    CGContextRelease(bc);
    if (!glyph) return nil;

    // 3. Compose on a dark / light tile, downsampling the 2x glyph smoothly.
    UIImage *out = [Renderer(info) imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGPathRef p = CreateIconPath(info.size, info.continuousCornerRadius);
        CGContextSaveGState(c);
        if (clip) { CGContextAddPath(c, p); CGContextClip(c); }
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        CGFloat dk[8] = { 0.204, 0.208, 0.231, 1,   0.090, 0.090, 0.106, 1 };
        CGFloat lt[8] = { 1.000, 1.000, 1.000, 1,   0.925, 0.933, 0.949, 1 };
        CGFloat locs[2] = { 0, 1 };
        CGGradientRef gr = CGGradientCreateWithColorComponents(rgb, dark ? dk : lt, locs, 2);
        CGContextDrawLinearGradient(c, gr, CGPointMake(0, 0), CGPointMake(0, info.size.height), 0);
        CGGradientRelease(gr);
        CGColorSpaceRelease(rgb);
        CGFloat gs = gGlyphScale;
        CGFloat w = info.size.width * gs, h = info.size.height * gs;
        // CGContextDrawImage is flipped in UIKit contexts -> flip manually.
        CGContextTranslateCTM(c, 0, info.size.height);
        CGContextScaleCTM(c, 1, -1);
        CGContextDrawImage(c, CGRectMake((info.size.width - w) / 2, (info.size.height - h) / 2, w, h), glyph);
        CGContextRestoreGState(c);
        CGPathRelease(p);
    }];
    CGImageRelease(glyph);
    return out;
}

// Wide / tall icons (resizable sizes): re-use the themed square icon as a source, take its tile
// gradient and glyph, and re-compose them on a wide/tall tile. Falls back to aspect-fill.
static UIImage *ComposeNonSquare(UIImage *src, SBIconImageInfo info, BOOL clip) {
    if (!src.CGImage) return nil;
    CGFloat sc = RenderScale(info);
    CGFloat side = MIN(info.size.width, info.size.height);
    size_t S = (size_t)ceil(side * sc) * 2;
    if (S < 32) return nil;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef bc = CGBitmapContextCreate(NULL, S, S, 8, S * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!bc) return nil;
    CGContextSetInterpolationQuality(bc, kCGInterpolationHigh);
    CGContextDrawImage(bc, CGRectMake(0, 0, S, S), src.CGImage);
    Px *px = (Px *)CGBitmapContextGetData(bc);
    if (!px) { CGContextRelease(bc); return nil; }

    size_t in = MAX((size_t)4, S / 40);
    size_t xs[3] = { S / 4, S / 2, 3 * S / 4 };
    Px tp[3], bp[3]; int nt = 0, nb = 0;
    for (int i = 0; i < 3; i++) {
        Px p = px[in * S + xs[i]];           if (p.a >= 250) tp[nt++] = p;
        Px q = px[(S - 1 - in) * S + xs[i]]; if (q.a >= 250) bp[nb++] = q;
    }
    CGFloat tr = 0, tg = 0, tb = 0, br = 0, bg = 0, bb = 0, dev = 0;
    BOOL flat = (nt >= 2 && nb >= 2);
    if (flat) {
        for (int i = 0; i < nt; i++) { tr += tp[i].r; tg += tp[i].g; tb += tp[i].b; }
        for (int i = 0; i < nb; i++) { br += bp[i].r; bg += bp[i].g; bb += bp[i].b; }
        tr /= nt; tg /= nt; tb /= nt; br /= nb; bg /= nb; bb /= nb;
        for (int i = 0; i < nt; i++) {
            CGFloat a = tp[i].r - tr, b = tp[i].g - tg, c = tp[i].b - tb;
            dev = MAX(dev, sqrt(a * a + b * b + c * c));
        }
        for (int i = 0; i < nb; i++) {
            CGFloat a = bp[i].r - br, b = bp[i].g - bg, c = bp[i].b - bb;
            dev = MAX(dev, sqrt(a * a + b * b + c * c));
        }
        if (dev > 34) flat = NO;
    }

    CGImageRef glyph = NULL;
    if (flat) {
        for (size_t y = 0; y < S; y++) {
            CGFloat t = (CGFloat)y / (S - 1);
            CGFloat er = tr + (br - tr) * t, eg = tg + (bg - tg) * t, eb = tb + (bb - tb) * t;
            for (size_t x = 0; x < S; x++) {
                size_t i = y * S + x;
                Px p = px[i];
                if (p.a == 0) continue;
                CGFloat r = p.r, g = p.g, b = p.b;
                if (p.a < 255) { r = r * 255.0 / p.a; g = g * 255.0 / p.a; b = b * 255.0 / p.a; }
                CGFloat dr = r - er, dg = g - eg, db = b - eb;
                CGFloat d = sqrt(dr * dr + dg * dg + db * db);
                CGFloat k = (d - 18.0) / (64.0 - 18.0);
                k = k < 0 ? 0 : (k > 1 ? 1 : k);
                CGFloat a = k * k * (3 - 2 * k) * (p.a / 255.0);
                px[i].r = (uint8_t)(r * a); px[i].g = (uint8_t)(g * a); px[i].b = (uint8_t)(b * a); px[i].a = (uint8_t)(a * 255);
            }
        }
        glyph = CGBitmapContextCreateImage(bc);
    }
    CGContextRelease(bc);

    UIImage *out = [Renderer(info) imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGSize sz = info.size;
        if (clip) {
            CGPathRef p = CreateIconPath(sz, info.continuousCornerRadius);
            CGContextAddPath(c, p);
            CGContextClip(c);
            CGPathRelease(p);
        }
        if (glyph) {
            CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
            CGFloat comps[8] = { tr / 255, tg / 255, tb / 255, 1,   br / 255, bg / 255, bb / 255, 1 };
            CGFloat locs[2] = { 0, 1 };
            CGGradientRef gr = CGGradientCreateWithColorComponents(rgb, comps, locs, 2);
            CGContextDrawLinearGradient(c, gr, CGPointMake(0, 0), CGPointMake(0, sz.height), 0);
            CGGradientRelease(gr);
            CGColorSpaceRelease(rgb);
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, 0, sz.height);
            CGContextScaleCTM(c, 1, -1);
            CGFloat gsz = side * gGlyphScale;
            CGContextDrawImage(c, CGRectMake((sz.width - gsz) / 2, (sz.height - gsz) / 2, gsz, gsz), glyph);
            CGContextRestoreGState(c);
        } else {
            CGFloat m = MAX(sz.width, sz.height);
            [src drawInRect:CGRectMake((sz.width - m) / 2, (sz.height - m) / 2, m, m)];
        }
    }];
    if (glyph) CGImageRelease(glyph);
    return out;
}

#pragma mark - hook

static UIImage *Process(id selfObj, UIImage *orig, SBIconImageInfo info, NSString *tag) {
    gCalls++;
    if (!gEnabled || !orig || info.size.width < 20) return orig;
    SBApplicationIcon *icon = selfObj;
    NSString *bid = nil;
    if ([icon respondsToSelector:@selector(applicationBundleID)]) bid = [icon applicationBundleID];
    if (!bid.length && [icon respondsToSelector:@selector(leafIdentifier)]) bid = [icon leafIdentifier];
    if (!bid.length) { Note(tag, @"no bundle id"); return orig; }
    NSString *key = [NSString stringWithFormat:@"%@ %@", tag, bid];
    BOOL clip = ![tag isEqualToString:@"unmasked"];
    @try {
        BOOL dark = IsDark();
        if (gResizeActive && fabs(info.size.width - info.size.height) > 3) {
            CGFloat side = MIN(info.size.width, info.size.height);
            SBIconImageInfo sq = info;
            sq.size = CGSizeMake(side, side);
            UIImage *srcImg = nil;
            if ([icon respondsToSelector:@selector(unmaskedIconImageWithInfo:)])
                srcImg = ((UIImage *(*)(id, SEL, SBIconImageInfo))objc_msgSend)(icon, @selector(unmaskedIconImageWithInfo:), sq);
            UIImage *wide = ComposeNonSquare(srcImg ?: orig, info, clip);
            if (wide) { Note(key, @"nonsquare"); return wide; }
            Note(key, @"nonsquare failed");
            return orig;
        }
        if (gRestyleOthers) {
            UIImage *rs = Restyle(orig, info, dark, clip);
            if (rs) { Note(key, @"restyle"); return rs; }
        }
    } @catch (NSException *e) {
        NSLog(@"[ColorOSIcons] %@ failed: %@", bid, e);
        Note(key, @"exception");
        return orig;
    }
    Note(key, @"unchanged");
    return orig;
}

%group HookGenerate
%hook SBApplicationIcon
- (UIImage *)generateIconImageWithInfo:(SBIconImageInfo)info {
    return Process(self, %orig, info, @"generate");
}
%end
%end

%group HookIconImage
%hook SBApplicationIcon
- (UIImage *)iconImageWithInfo:(SBIconImageInfo)info {
    return Process(self, %orig, info, @"iconImage");
}
%end
%end

%group HookUnmasked
%hook SBApplicationIcon
- (UIImage *)unmaskedIconImageWithInfo:(SBIconImageInfo)info {
    return Process(self, %orig, info, @"unmasked");
}
%end
%end

@interface SBIconImageView : UIView
@end

// "Icon size": scales the icon picture itself (apps and folders), label and grid stay put.
%group HookImageView
%hook SBIconImageView
- (void)layoutSubviews {
    %orig;
    CGFloat sc = gEnabled ? gIconScale : 1.0;
    ((UIView *)self).transform = (fabs(sc - 1.0) < 0.01) ? CGAffineTransformIdentity : CGAffineTransformMakeScale(sc, sc);
}
%end
%end

#pragma mark - quick panel (shown while the home screen is in edit mode)

static void RespringNow(void) {
    [[NSFileManager defaultManager] removeItemAtPath:kMarker error:nil];
    id app = [UIApplication sharedApplication];
    if ([app respondsToSelector:@selector(_relaunchSpringBoardNow)])
        [(SpringBoard *)app _relaunchSpringBoardNow];
    else
        exit(0);
}

static void SetPref(NSString *key, id value) {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kDomain];
    [d setObject:value forKey:key];
    [d synchronize];
    loadPrefs();
}

static UIView *gPanel = nil;
static BOOL gPanelCollapsed = NO;

static void HidePanel(void) {
    STEP("HidePanel");
    UIView *p = gPanel;
    gPanel = nil;
    if (!p) return;
    [UIView animateWithDuration:0.2 animations:^{ p.alpha = 0; } completion:^(BOOL f) { [p removeFromSuperview]; }];
}

static UILabel *PanelLabel(NSString *text, CGRect frame, CGFloat size, UIFontWeight weight) {
    UILabel *l = [[UILabel alloc] initWithFrame:frame];
    l.text = text;
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:size weight:weight];
    return l;
}

static void ShowPanel(UIViewController *vc) {
    STEP("ShowPanel");
    if (gPanel) { [gPanel removeFromSuperview]; gPanel = nil; }
    UIView *host = vc.view;
    if (!host || host.bounds.size.width < 100) return;

    CGFloat w = MIN(host.bounds.size.width - 32, 420), h = 196;
    CGFloat bottom = host.safeAreaInsets.bottom;
    UIVisualEffectView *panel = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
    panel.frame = CGRectMake((host.bounds.size.width - w) / 2, host.bounds.size.height - h - bottom - 24, w, h);
    panel.layer.cornerRadius = 26;
    panel.layer.cornerCurve = kCACornerCurveContinuous;
    panel.clipsToBounds = YES;
    panel.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleLeftMargin |
                             UIViewAutoresizingFlexibleRightMargin;
    UIView *c = panel.contentView;

    [c addSubview:PanelLabel(gResizeActive ? @"Тема и размер иконок" : @"Тема и размер (растягивание ОТКЛ.)", CGRectMake(18, 12, w - 36, 22), 16, UIFontWeightSemibold)];

    NSArray<NSString *> *values = @[@"auto", @"light", @"dark"];
    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"Авто", @"Светлая", @"Тёмная"]];
    seg.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    seg.frame = CGRectMake(18, 42, w - 36, 32);
    NSUInteger idx = [values indexOfObject:gStyle];
    seg.selectedSegmentIndex = idx == NSNotFound ? 0 : idx;
    __weak UISegmentedControl *wseg = seg;
    [seg addAction:[UIAction actionWithHandler:^(UIAction *a) {
        SetPref(@"style", values[MAX(0, wseg.selectedSegmentIndex)]);
    }] forControlEvents:UIControlEventValueChanged];
    [c addSubview:seg];

    [c addSubview:PanelLabel(@"Размер", CGRectMake(18, 88, 70, 30), 15, UIFontWeightRegular)];
    UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(88, 88, w - 88 - 18, 30)];
    sl.minimumValue = 0.7; sl.maximumValue = 1.3; sl.value = gIconScale;
    sl.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    __weak UISlider *wsl = sl;
    [sl addAction:[UIAction actionWithHandler:^(UIAction *a) {
        float v = wsl.value;
        if (fabsf(v - 1.0f) < 0.04f) { v = 1.0f; wsl.value = v; }   // snap to 100%
        SetPref(@"iconScale", @(v));
    }] forControlEvents:UIControlEventValueChanged];
    [c addSubview:sl];

    UIButton *apply = [UIButton buttonWithType:UIButtonTypeSystem];
    apply.frame = CGRectMake(18, h - 62, w - 36, 44);
    apply.backgroundColor = [UIColor colorWithRed:0.22 green:0.78 blue:0.42 alpha:1];
    apply.layer.cornerRadius = 14;
    apply.layer.cornerCurve = kCACornerCurveContinuous;
    [apply setTitle:@"Применить (респринг)" forState:UIControlStateNormal];
    [apply setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    apply.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [apply addAction:[UIAction actionWithHandler:^(UIAction *a) { RespringNow(); }]
        forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:apply];

    // Grabber + header: tap to slide the panel down (only the strip stays), tap the strip to bring it back.
    UIView *grab = [[UIView alloc] initWithFrame:CGRectMake((w - 40) / 2, 6, 40, 5)];
    grab.backgroundColor = [UIColor colorWithWhite:1 alpha:0.55];
    grab.layer.cornerRadius = 2.5;
    grab.userInteractionEnabled = NO;
    [c addSubview:grab];
    UIButton *hdr = [UIButton buttonWithType:UIButtonTypeCustom];
    hdr.frame = CGRectMake(0, 0, w, 38);
    __weak UIView *wp = panel;
    [hdr addAction:[UIAction actionWithHandler:^(UIAction *a) {
        UIView *p = wp;
        if (!p) return;
        gPanelCollapsed = !gPanelCollapsed;
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.3
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{ p.transform = gPanelCollapsed ? CGAffineTransformMakeTranslation(0, h - 30 + 24 + bottom) : CGAffineTransformIdentity; }
                         completion:nil];
    }] forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:hdr];

    panel.alpha = 0;
    if (gPanelCollapsed) panel.transform = CGAffineTransformMakeTranslation(0, h - 30 + 24 + bottom);
    [host addSubview:panel];
    [host bringSubviewToFront:panel];
    gPanel = panel;
    [UIView animateWithDuration:0.25 animations:^{ panel.alpha = 1; }];
}

@interface SBRootFolderController : UIViewController
@end

%group HookEditing
%hook SBRootFolderController
- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
    STEP("RootFolderController setEditing");
    COIDiag([NSString stringWithFormat:@"EDITING -> %d", editing]);
    %orig;
    gEditing = editing;
    if (gResizeActive) {
        UIView *rv = ((UIViewController *)self).view;
        dispatch_async(dispatch_get_main_queue(), ^{ RefreshIconViews(rv); });
    }
    if (!gEnabled || !gQuickPanel) { HidePanel(); return; }
    UIViewController *vc = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (editing) ShowPanel(vc); else HidePanel();
    });
}
%end
%end

#pragma mark - folders: open an app straight from the folder icon (no need to open the folder)

static __weak UIView *gTouchView = nil;
static CGPoint gTouchPoint;

static NSUInteger UIntCall(id obj, SEL sel) {
    return [obj respondsToSelector:sel] ? ((NSUInteger (*)(id, SEL))objc_msgSend)(obj, sel) : 0;
}

// If the last touch landed on one of the mini icons of a folder icon, launch that app and return YES.
static BOOL TryLaunchFromFolderIcon(id iconViewObj) {
    @try {
        UIView *iv = iconViewObj;
        if (![iv isKindOfClass:[UIView class]] || iv != gTouchView) return NO;
        if ([iv respondsToSelector:@selector(isEditing)] &&
            ((BOOL (*)(id, SEL))objc_msgSend)(iv, @selector(isEditing))) return NO;

        id icon = [(SBIconView *)iv icon];
        Class folderIconClass = NSClassFromString(@"SBFolderIcon");
        if (!folderIconClass || ![icon isKindOfClass:folderIconClass]) return NO;
        // only a stretched folder shows launchable apps; a normal 1x1 folder just opens
        NSUInteger fcls = gOverlay ? COIClassOfIcon(icon) : UIntCall(icon, @selector(gridSizeClass));
        if (fcls <= 1) return NO;

        UIView *bigv = gOverlay ? [iv viewWithTag:COI_BIGTAG] : nil;
        if (bigv) {   // our own folder picture: the minis are plain image views that remember their icon
            CGPoint bp = [iv convertPoint:gTouchPoint toView:bigv];
            for (UIView *s in bigv.subviews) {
                id target = objc_getAssociatedObject(s, @selector(coiMini));
                if (!target || !CGRectContainsPoint(CGRectInset(s.frame, -4, -4), bp)) continue;
                if ([target respondsToSelector:@selector(isLaunchEnabled)] &&
                    !((BOOL (*)(id, SEL))objc_msgSend)(target, @selector(isLaunchEnabled))) return NO;
                SEL launch = @selector(launchFromLocation:context:);
                if (![target respondsToSelector:launch]) return NO;
                id loc = [iv respondsToSelector:@selector(location)] ? [iv performSelector:@selector(location)] : nil;
                ((void (*)(id, SEL, id, id))objc_msgSend)(target, launch, loc, nil);
                Note(@"folder launch", NSStringFromClass([target class]));
                return YES;
            }
            return NO;
        }
        UIView *img = COIImg(iv);
        SEL fSel = @selector(frameForMiniIconAtIndex:);
        if (![img respondsToSelector:fSel]) { Note(@"folder", @"no frameForMiniIconAtIndex:"); return NO; }

        NSUInteger first = UIntCall(img, @selector(firstVisibleMiniIconIndex));
        NSUInteger last = UIntCall(img, @selector(lastVisibleMiniIconIndex));
        NSUInteger listIdx = UIntCall(img, @selector(visibleMiniIconListIndex));
        if (last < first || last - first > 30) { Note(@"folder", @"bad index range"); return NO; }

        CGPoint p = [iv convertPoint:gTouchPoint toView:img];
        id folder = [icon respondsToSelector:@selector(folder)] ? [icon performSelector:@selector(folder)] : nil;
        NSArray *lists = [folder respondsToSelector:@selector(lists)] ? [folder performSelector:@selector(lists)] : nil;
        if (listIdx >= lists.count) { Note(@"folder", @"no list"); return NO; }
        id list = lists[listIdx];
        NSArray *icons = [list respondsToSelector:@selector(icons)] ? [list performSelector:@selector(icons)] : nil;

        for (NSUInteger k = first; k <= last; k++) {
            CGRect r = ((CGRect (*)(id, SEL, NSUInteger))objc_msgSend)(img, fSel, k);
            if (!CGRectContainsPoint(CGRectInset(r, -2, -2), p)) continue;
            if (k >= icons.count) { Note(@"folder", @"mini index out of range"); return NO; }
            id target = icons[k];
            if ([target isKindOfClass:folderIconClass]) return NO;
            if ([target respondsToSelector:@selector(isLaunchEnabled)] &&
                !((BOOL (*)(id, SEL))objc_msgSend)(target, @selector(isLaunchEnabled))) return NO;
            SEL launch = @selector(launchFromLocation:context:);
            if (![target respondsToSelector:launch]) { Note(@"folder", @"no launchFromLocation"); return NO; }
            id loc = [iv respondsToSelector:@selector(location)] ? [iv performSelector:@selector(location)] : nil;
            ((void (*)(id, SEL, id, id))objc_msgSend)(target, launch, loc, nil);
            Note(@"folder launch", NSStringFromClass([target class]));
            return YES;
        }
    } @catch (NSException *e) {
        Note(@"folder", [NSString stringWithFormat:@"exception %@", e.name]);
    }
    return NO;
}

%group HookFolderLaunch
%hook SBIconView
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    STEP("touchesBegan");
    if (t) { gTouchView = (UIView *)self; gTouchPoint = [t locationInView:(UIView *)self]; }
    %orig;
}
%end
%hook SBHIconManager
- (void)iconTapped:(id)iconView {
    STEP("iconTapped");
    if (gEnabled && gFolderLaunch && TryLaunchFromFolderIcon(iconView)) return;
    %orig;
}
%end
%end

#pragma mark - resizable icons and folders (2x1, 1x2, 2x2)

static void RefreshIconViews(UIView *root) {
    Class iv = NSClassFromString(@"SBIconView");
    if (!root || !iv) return;
    if ([root isKindOfClass:iv]) [root setNeedsLayout];
    for (UIView *sub in root.subviews) RefreshIconViews(sub);
}

static id Call0(id o, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    return (o && [o respondsToSelector:sel]) ? ((id (*)(id, SEL))objc_msgSend)(o, sel) : nil;
}

static NSString *IconKey(id icon) {
    for (NSString *n in @[@"applicationBundleID", @"uniqueIdentifier", @"nodeIdentifier", @"leafIdentifier"]) {
        id v = Call0(icon, n);
        if ([v isKindOfClass:[NSString class]] && [v length]) return v;
    }
    return nil;
}

static SBHIconGridSizeClassSizes CustomizeSizes(SBHIconGridSizeClassSizes s) {
    if (!gResizeActive) return s;
    if (s.sizes[0].columns != 1 || s.sizes[0].rows != 1) return s;
    s.sizes[1] = (SBHIconGridSize){ 2, 1 };   // class 2: wide
    s.sizes[2] = (SBHIconGridSize){ 1, 2 };   // class 3: tall
    s.sizes[3] = (SBHIconGridSize){ 2, 2 };   // class 4: big
    return s;
}

static SBHIconGridSize CustomizeSize(NSUInteger cls, SBHIconGridSize o) {
    switch (cls) {
        case 2: return (SBHIconGridSize){ 2, 1 };
        case 3: return (SBHIconGridSize){ 1, 2 };
        case 4: return (SBHIconGridSize){ 2, 2 };
    }
    return o;
}

// n1 = native info of the 1x1 class, n2 = native info of the 2x2 ("small") class
static SBIconImageInfo CustomInfo(NSUInteger cls, SBIconImageInfo n1, SBIconImageInfo n2) {
    SBIconImageInfo r = n1;
    switch (cls) {
        case 2: r.size = CGSizeMake(n2.size.width, n1.size.height); break;
        case 3: r.size = CGSizeMake(n1.size.width, n2.size.height); break;
        case 4: r.size = n2.size; break;
    }
    return r;
}

// Custom resize classes: image info for the wide / tall / big sizes.
static __thread int gInfoDepth = 0;

static SBIconImageInfo COIFinalInfo(NSUInteger cls, SBIconImageInfo n1, SBIconImageInfo n2, SBIconImageInfo nc) {
    SBIconImageInfo r = CustomClass(cls) ? CustomInfo(cls, n1, n2) : nc;
    return r;
}

%group HookInfo
%hook SBIconListGridLayoutConfiguration
- (SBIconImageInfo)iconImageInfoForGridSizeClass:(NSUInteger)cls {
    if (gInfoDepth > 0) return %orig;
    gInfoDepth++;
    SBIconImageInfo n1 = %orig(1), n2 = %orig(2), nc = %orig(cls);
    gInfoDepth--;
    return COIFinalInfo(cls, n1, n2, nc);
}
%end
%hook SBIconListGridLayout
- (SBIconImageInfo)iconImageInfoForGridSizeClass:(NSUInteger)cls {
    if (gInfoDepth > 0) return %orig;
    gInfoDepth++;
    SBIconImageInfo n1 = %orig(1), n2 = %orig(2), nc = %orig(cls);
    gInfoDepth--;
    return COIFinalInfo(cls, n1, n2, nc);
}
%end
%hook SBIconListView
- (SBIconImageInfo)iconImageInfoForGridSizeClass:(NSUInteger)cls {
    if (gInfoDepth > 0) return %orig;
    gInfoDepth++;
    SBIconImageInfo n1 = %orig(1), n2 = %orig(2), nc = %orig(cls);
    gInfoDepth--;
    return COIFinalInfo(cls, n1, n2, nc);
}
- (CGSize)iconImageSizeForGridSizeClass:(NSUInteger)cls {
    if (gInfoDepth > 0) return %orig;
    gInfoDepth++;
    SBIconImageInfo n1 = { %orig(1), 1.0, 0.0 }, n2 = { %orig(2), 1.0, 0.0 }, nc = { %orig(cls), 1.0, 0.0 };
    gInfoDepth--;
    return COIFinalInfo(cls, n1, n2, nc).size;
}
%end
%end

static NSUInteger ExtendSupported(id icon, NSUInteger m) {
    if (!gResizeActive) return m;
    if (!gBaseBit && m && (m & (m - 1)) == 0) {
        gBaseBit = m;
        Note(@"classcheck", [NSString stringWithFormat:@"base mask %lu, gridSizeClass %lu",
                             (unsigned long)m, (unsigned long)UIntCall(icon, @selector(gridSizeClass))]);
    }
    if (!gBaseBit) return m;
    return m | (gBaseBit << 1) | (gBaseBit << 2) | (gBaseBit << 3);
}

static void SaveSize(NSString *key, NSUInteger cls) {
    if (!key) return;
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kDomain];
    NSMutableDictionary *m = [[d dictionaryForKey:@"sizes"] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (cls <= 1) [m removeObjectForKey:key]; else m[key] = @(cls);
    [d setObject:m forKey:@"sizes"];
    [d synchronize];
}

static void ResizeIconView(UIView *iv, NSUInteger cls) {
    @try {
        id icon = [(SBIconView *)iv icon];
        Class lvClass = NSClassFromString(@"SBIconListView");
        UIView *lv = iv;
        while (lv && ![lv isKindOfClass:lvClass]) lv = lv.superview;
        if (!icon || !lv) { Note(@"resize", @"no list view"); return; }
        id model = Call0(lv, @"model");
        NSUInteger opts = UIntCall(lv, @selector(gridCellInfoOptions));
        SEL sel = @selector(changeGridSizeClassOfContainedIcon:toGridSizeClass:gridCellInfoOptions:);
        if (![model respondsToSelector:sel]) { Note(@"resize", @"model cannot change size class"); return; }
        ((id (*)(id, SEL, id, NSUInteger, NSUInteger))objc_msgSend)(model, sel, icon, cls, opts);
        SaveSize(IconKey(icon), cls);
        Note(@"resize", [NSString stringWithFormat:@"%@ -> %lu", IconKey(icon), (unsigned long)cls]);
        [lv setNeedsLayout];
        [lv layoutIfNeeded];
    } @catch (NSException *e) {
        Note(@"resize", [NSString stringWithFormat:@"exception %@", e.name]);
    }
}

// Re-apply sizes after a respring (SpringBoard may not persist custom sizes for app icons itself).
static void ReapplySizes(void) {
    @try {
        NSDictionary *sizes = [[[NSUserDefaults alloc] initWithSuiteName:kDomain] dictionaryForKey:@"sizes"];
        if (!sizes.count) return;
        id ctrl = Call0(NSClassFromString(@"SBIconController"), @"sharedInstance");
        id mgr = Call0(ctrl, @"iconManager");
        id model = Call0(mgr, @"iconModel") ?: Call0(ctrl, @"model");
        id root = Call0(model, @"rootFolder");
        NSArray *lists = Call0(root, @"lists");
        NSUInteger opts = UIntCall(mgr, @selector(gridCellInfoOptions));
        SEL sel = @selector(changeGridSizeClassOfContainedIcon:toGridSizeClass:gridCellInfoOptions:);
        int n = 0;
        for (id list in lists) {
            NSArray *icons = [Call0(list, @"icons") copy];
            for (id icon in icons) {
                NSString *key = IconKey(icon);
                NSNumber *want = key ? sizes[key] : nil;
                if (!want || ![list respondsToSelector:sel]) continue;
                if (UIntCall(icon, @selector(gridSizeClass)) == want.unsignedIntegerValue) continue;
                ((id (*)(id, SEL, id, NSUInteger, NSUInteger))objc_msgSend)(list, sel, icon, want.unsignedIntegerValue, opts);
                n++;
            }
        }
        Note(@"reapply", [NSString stringWithFormat:@"%d changed (lists=%lu)", n, (unsigned long)lists.count]);
    } @catch (NSException *e) {
        Note(@"reapply", [NSString stringWithFormat:@"exception %@", e.name]);
    }
}

#pragma mark corner-arc handle: stretch an icon / folder freely by dragging (edit mode)

static const NSInteger kHandleTag = 0xC0105;

static __weak UIView *gDragView = nil;
static __weak UIView *gDragVis = nil;
static __weak UIScrollView *gDragScroll = nil;
static BOOL gDragScrollWas = YES;
static CGPoint gDragStart;
static CGRect gDragBase;                 // icon image rect (icon view coordinates) when the drag began
static CGSize gSizes[5];                 // image size of grid classes 1..4
static NSUInteger gDragStartClass = 1, gDragClass = 1;
static CAShapeLayer *gOutline = nil;
static UISelectionFeedbackGenerator *gTick = nil;

static inline CGFloat COIClamp(CGFloat v, CGFloat lo, CGFloat hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline CGFloat COITileRadius(CGSize s) { return MIN(0.225 * MIN(s.width, s.height), 30.0); }
static inline NSUInteger COIClassForSpan(BOOL wide, BOOL tall) { return wide ? (tall ? 4 : 2) : (tall ? 3 : 1); }

static UIView *COIListViewOf(UIView *v) {
    Class lc = NSClassFromString(@"SBIconListView");
    if (!lc) return nil;
    while (v && ![v isKindOfClass:lc]) v = v.superview;
    return v;
}


#pragma mark overlay layout engine (mode "overlay": icons are packed by us, SpringBoard grid classes stay untouched)

static const NSInteger kBigTag = COI_BIGTAG;
static const void *kSpanKey = &kSpanKey;      // NSNumber: size class of this icon view (2..4)
static const void *kRectKey = &kRectKey;      // NSValue: image rect inside the icon view
static const void *kLabelKey = &kLabelKey;    // NSNumber: label center y inside the icon view
static const void *kHidKey = &kHidKey;        // NSNumber: we hid the native image
static const void *kGeoKey = &kGeoKey;
static const void *kIconKey = &kIconKey;      // NSValue (non-retained) of the icon the state belongs to
static const void *kCellKey = &kCellKey;      // NSValue: native cell size to go back to

static NSDictionary *gSizeMap = nil;
static void COIReloadSizes(void) {
    gSizeMap = [[[NSUserDefaults alloc] initWithSuiteName:kDomain] dictionaryForKey:@"sizes"] ?: @{};
}

typedef struct { int w, h; } COISpan;
static COISpan COISpanForClass(NSUInteger c) {
    switch (c) {
        case 2: return (COISpan){ 2, 1 };
        case 3: return (COISpan){ 1, 2 };
        case 4: return (COISpan){ 2, 2 };
    }
    return (COISpan){ 1, 1 };
}

static NSUInteger COIClassOfIcon(id icon) {
    NSString *k = IconKey(icon);
    NSNumber *n = k ? gSizeMap[k] : nil;
    NSUInteger c = n.unsignedIntegerValue;
    return (c >= 2 && c <= 4) ? c : 1;
}

@interface COIGeo : NSObject
@property (nonatomic) CGFloat x0, y0, px, py, cw, ch, iw, ih, ix, iy, labelGap, badgeDx, badgeDy;
@property (nonatomic) NSInteger cols, rows;
@property (nonatomic) CGSize listSize;
@end
@implementation COIGeo @end
static COIGeo *gGoodGeo = nil;      // lattice measured on a calm page, reused for all pages
static CGFloat gGoodW = 0;

@interface COIPlace : NSObject
@property (nonatomic, strong) UIView *v;
@property (nonatomic) NSInteger c, r, w, h;
@property (nonatomic) NSUInteger cls;
@end
@implementation COIPlace @end

static const char *gWhy = "";

// Small append-only log for overlay problems: /var/mobile/Library/ColorOSIcons/overlay.txt (max ~24 KB).
static void COILog(NSString *line) {
    static NSFileHandle *fh = nil;
    static NSUInteger written = 0;
    COIDiag(line);
    if (written > 24000) return;
    if (!fh) {
        NSString *p = [kDebugDir stringByAppendingString:@"/overlay.txt"];
        [[NSFileManager defaultManager] createFileAtPath:p contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:p];
    }
    NSData *d = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    @try { [fh writeData:d]; written += d.length; } @catch (NSException *e) {}
}
static const void *kPinKey = &kPinKey;        // COIPin: where SpringBoard must keep this icon view
static const void *kShadowCKey = &kShadowCKey; // NSValue CGPoint: the center SpringBoard last asked for
static const void *kShadowSKey = &kShadowSKey; // NSValue CGSize: the size SpringBoard last asked for
static const void *kPendingKey = &kPendingKey;
static const void *kSigKey = &kSigKey;
static const void *kBadgeKey = &kBadgeKey;    // NSValue CGPoint: where the badge belongs on a stretched icon

@interface COIPin : NSObject
@property (nonatomic) CGPoint c;
@property (nonatomic) CGSize s;
@property (nonatomic, weak) UIView *lv;
@property (nonatomic, weak) id icon;
@end
@implementation COIPin @end

static BOOL gInPass = NO;
static NSUInteger gBadgeKills = 0;

static COIPin *COIPinFor(UIView *v) {
    if (!gOverlay) return nil;
    COIPin *p = objc_getAssociatedObject(v, kPinKey);
    if (!p || !p.lv || p.lv != v.superview) return nil;
    id icon = [(SBIconView *)v icon];
    // an icon the user is dragging around must follow the finger, not our pin
    SEL gs = NSSelectorFromString(@"isGrabbed");
    if ([v respondsToSelector:gs] && ((BOOL (*)(id, SEL))objc_msgSend)(v, gs)) return nil;
    return (icon && p.icon == icon) ? p : nil;
}

static CGPoint COINativeCenter(UIView *v) {
    NSValue *s = objc_getAssociatedObject(v, kShadowCKey);
    return s ? s.CGPointValue : v.center;
}
static CGSize COINativeSize(UIView *v) {
    NSValue *s = objc_getAssociatedObject(v, kShadowSKey);
    return s ? s.CGSizeValue : v.bounds.size;
}

static BOOL COIIsRootPage(UIView *lv) {
    STEP("IsRootPage");
    if (!lv || [NSStringFromClass([lv class]) containsString:@"Dock"]) return NO;
    id folder = Call0(Call0(lv, @"model"), @"folder");
    if (folder && ![NSStringFromClass([folder class]) containsString:@"Root"]) return NO;
    return YES;
}

static NSArray<NSNumber *> *COICluster(NSArray<NSNumber *> *vals, CGFloat tol) {
    NSArray *s = [vals sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *out = [NSMutableArray array];
    for (NSNumber *n in s)
        if (!out.count || n.doubleValue - [out.lastObject doubleValue] > tol) [out addObject:n];
    return out;
}

static CGFloat COIPitch(NSArray<NSNumber *> *c) {
    CGFloat m = 0;
    for (NSUInteger i = 1; i < c.count; i++) {
        CGFloat d = c[i].doubleValue - c[i - 1].doubleValue;
        if (m == 0 || d < m) m = d;
    }
    return m;
}

static NSUInteger COIUInt(id o, NSString *sel) {
    SEL s = NSSelectorFromString(sel);
    return (o && [o respondsToSelector:s]) ? ((NSUInteger (*)(id, SEL))objc_msgSend)(o, s) : 0;
}

static UIView *COIBadgeOf(UIView *iv) {
    @try {
        id v = nil;
        @try { v = [iv valueForKey:@"_accessoryView"]; } @catch (NSException *e) { v = nil; }
        if ([v isKindOfClass:[UIView class]] && ![(UIView *)v isHidden]) return v;
    } @catch (NSException *e) {}
    for (UIView *s in iv.subviews)
        if ([NSStringFromClass([s class]) containsString:@"Badge"] && !s.hidden) return s;
    return nil;
}

static UIView *COILabelOf(UIView *iv) {
    @try {
        for (NSString *k in @[@"_labelView", @"labelView"]) {
            id v = nil;
            @try { v = [iv valueForKey:k]; } @catch (NSException *e) { v = nil; }
            if ([v isKindOfClass:[UIView class]]) return v;
        }
    } @catch (NSException *e) {}
    return nil;
}

// Measure the native lattice from the positions SpringBoard itself asked for (shadow values).
static COIGeo *COIMeasure(UIView *lv, NSArray<UIView *> *mov, NSArray<UIView *> *obs) {
    // Once a trustworthy lattice is known it is reused for every page: measuring again while SpringBoard
    // animates (unlock, page swipe, lazily created pages) gives garbage and shuffles the whole screen.
    if (gGoodGeo && fabs(gGoodW - lv.bounds.size.width) < 1) {
        objc_setAssociatedObject(lv, kGeoKey, gGoodGeo, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return gGoodGeo;
    }
    COIGeo *cached = objc_getAssociatedObject(lv, kGeoKey);
    if (cached && CGSizeEqualToSize(cached.listSize, lv.bounds.size)) return cached;

    NSMutableArray *xs = [NSMutableArray array], *ys = [NSMutableArray array];
    UIView *ref = nil;
    for (UIView *v in mov) {
        CGPoint c = COINativeCenter(v);
        [xs addObject:@(c.x)];
        [ys addObject:@(c.y)];
        CGSize s = COINativeSize(v);
        if (objc_getAssociatedObject(v, kSpanKey)) continue;     // image view of a stretched icon is not native
        if (!ref || s.width * s.height < COINativeSize(ref).width * COINativeSize(ref).height) ref = v;
    }
    NSArray *cx = COICluster(xs, 4), *cy = COICluster(ys, 4);
    if (!ref || cx.count < 2) { gWhy = "measure: <2 columns visible yet"; return cached; }
    COIGeo *g = [COIGeo new];
    g.listSize = lv.bounds.size;
    g.px = COIPitch(cx);
    CGSize cell = COINativeSize(ref);
    g.py = cy.count >= 2 ? COIPitch(cy) : 0;
    if (g.py < 10) g.py = cell.height * 1.12;
    g.cw = cell.width;
    g.ch = cell.height;
    g.x0 = [cx.firstObject doubleValue];
    g.y0 = [cy.firstObject doubleValue];
    for (UIView *o in obs) {
        CGFloat ot = CGRectGetMinY(o.frame) + g.ch / 2;
        if (ot < g.y0 - g.py * 0.5) g.y0 -= round((g.y0 - ot) / g.py) * g.py;
        CGFloat ol = CGRectGetMinX(o.frame) + g.cw / 2;
        if (ol < g.x0 - g.px * 0.5) g.x0 -= round((g.x0 - ol) / g.px) * g.px;
    }
    UIView *img = COIImg(ref);
    if (![img isKindOfClass:[UIView class]]) { gWhy = "measure: no image view"; return cached; }
    g.iw = img.bounds.size.width;
    g.ih = img.bounds.size.height;
    g.ix = (g.cw - g.iw) / 2;
    g.iy = img.center.y - g.ih / 2;
    UIView *lab = COILabelOf(ref);
    g.labelGap = lab ? (lab.center.y - (g.iy + g.ih)) : NAN;
    g.badgeDx = NAN; g.badgeDy = NAN;
    NSUInteger cols = COIUInt(lv, @"iconColumnsForCurrentOrientation");
    NSUInteger rows = COIUInt(lv, @"iconRowsForCurrentOrientation");
    g.cols = (cols >= 2 && cols <= 12) ? (NSInteger)cols : (NSInteger)cx.count;
    g.rows = (rows >= 2 && rows <= 14) ? (NSInteger)rows : 0;
    if (g.iw < 8 || g.ih < 8 || g.px < 20) { gWhy = "measure: bad numbers"; return cached; }
    objc_setAssociatedObject(lv, kGeoKey, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (cx.count >= 3 && cy.count >= 2 && g.px > g.cw * 0.9 && g.py > g.ch * 0.9 && lv.bounds.size.width > 200) {
        gGoodGeo = g;
        gGoodW = lv.bounds.size.width;
        COIDiag([NSString stringWithFormat:@"GOOD GEO stored: px=%.1f py=%.1f x0=%.1f y0=%.1f cw=%.1f ch=%.1f iw=%.1f ih=%.1f cols=%ld rows=%ld listW=%.0f",
                 g.px, g.py, g.x0, g.y0, g.cw, g.ch, g.iw, g.ih, (long)g.cols, (long)g.rows, lv.bounds.size.width]);
    }
    return g;
}

// Packs every app / folder of the page in model order into the first free cells, widgets are obstacles.
static NSArray<COIPlace *> *COIPlan(UIView *lv, COIGeo **outGeo) {
    STEP("COIPlan");
    Class ivc = NSClassFromString(@"SBIconView"), ac = NSClassFromString(@"SBApplicationIcon"),
          fc = NSClassFromString(@"SBFolderIcon");
    NSMutableArray<UIView *> *mov = [NSMutableArray array], *obs = [NSMutableArray array];
    for (UIView *s in lv.subviews) {
        if (![s isKindOfClass:ivc] || s.hidden) continue;
        id icon = [(SBIconView *)s icon];
        if (!icon) continue;
        if ([icon isKindOfClass:ac] || [icon isKindOfClass:fc]) [mov addObject:s];
        else if (!CGRectIsEmpty(s.bounds)) [obs addObject:s];
    }
    if (!mov.count) { gWhy = "no app icons on page"; return nil; }
    COIGeo *g = COIMeasure(lv, mov, obs);
    if (!g) return nil;
    if (outGeo) *outGeo = g;

    // Every app / folder of the page gets a cell in model order, even when its view does not exist yet
    // (pages that are off screen create their views lazily) - otherwise later icons slide into its cell.
    NSMutableDictionary *byIcon = [NSMutableDictionary dictionary];
    for (UIView *s in lv.subviews) {
        if (![s isKindOfClass:ivc] || s.hidden) continue;
        id ic = [(SBIconView *)s icon];
        if (ic) byIcon[[NSValue valueWithNonretainedObject:ic]] = s;
    }
    NSMutableArray *entries = [NSMutableArray array];     // @[icon, view or NSNull]
    NSArray *icons = Call0(Call0(lv, @"model"), @"icons");
    if ([icons isKindOfClass:[NSArray class]] && icons.count) {
        for (id ic in icons) {
            UIView *v = byIcon[[NSValue valueWithNonretainedObject:ic]];
            BOOL movable = [ic isKindOfClass:ac] || [ic isKindOfClass:fc];
            if (!movable) {
                if (!v) { gWhy = "widget view not created yet"; return nil; }
                continue;
            }
            [entries addObject:@[ic, v ?: (id)[NSNull null]]];
        }
    } else {
        NSArray *rest = [mov sortedArrayUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
            CGPoint ca = COINativeCenter(a), cb = COINativeCenter(b);
            if (fabs(ca.y - cb.y) > 4) return ca.y < cb.y ? NSOrderedAscending : NSOrderedDescending;
            return ca.x < cb.x ? NSOrderedAscending : NSOrderedDescending;
        }];
        for (UIView *v in rest) [entries addObject:@[[(SBIconView *)v icon], v]];
    }

    NSInteger cols = g.cols;
    NSInteger rows = g.rows;
    if (rows <= 0) {
        NSInteger last = 0;
        for (UIView *v in mov) last = MAX(last, (NSInteger)lround((COINativeCenter(v).y - g.y0) / g.py));
        for (UIView *o in obs) last = MAX(last, (NSInteger)lround((CGRectGetMaxY(o.frame) - g.ch / 2 - g.y0) / g.py));
        rows = last + 1;
    }
    if (cols < 1 || rows < 1 || cols > 12 || rows > 14) { gWhy = "bad cols/rows"; return nil; }
    BOOL blocked[14][12];
    memset(blocked, 0, sizeof(blocked));
    for (UIView *o in obs) {
        CGRect fr = CGRectInset(o.frame, -2, -2);
        for (NSInteger r = 0; r < rows; r++)
            for (NSInteger c = 0; c < cols; c++)
                if (CGRectContainsPoint(fr, CGPointMake(g.x0 + c * g.px, g.y0 + r * g.py))) blocked[r][c] = YES;
    }
    NSMutableArray<COIPlace *> *out = [NSMutableArray array];
    for (NSArray *en in entries) {
        id vv = en[1];
        UIView *v = [vv isKindOfClass:[UIView class]] ? vv : nil;
        NSUInteger cls = COIClassOfIcon(en[0]);
        COISpan sp = COISpanForClass(cls);
        if (sp.w > cols) { sp.w = (int)cols; cls = sp.h > 1 ? 3 : 1; }
        BOOL placed = NO;
        for (NSInteger r = 0; r + sp.h <= rows && !placed; r++) {
            for (NSInteger c = 0; c + sp.w <= cols && !placed; c++) {
                BOOL free = YES;
                for (int dr = 0; dr < sp.h && free; dr++)
                    for (int dc = 0; dc < sp.w; dc++)
                        if (blocked[r + dr][c + dc]) { free = NO; break; }
                if (!free) continue;
                for (int dr = 0; dr < sp.h; dr++)
                    for (int dc = 0; dc < sp.w; dc++) blocked[r + dr][c + dc] = YES;
                if (v) {
                    COIPlace *p = [COIPlace new];
                    p.v = v; p.c = c; p.r = r; p.w = sp.w; p.h = sp.h; p.cls = cls;
                    [out addObject:p];
                }
                placed = YES;
            }
        }
        if (!placed) { gWhy = "no free cells"; return nil; }
    }
    return out;
}

static NSHashTable *gLists = nil;     // every icon list view we have seen (weak)
static void COISnapshotSoon(NSString *reason, double delay);

static void COIPass(UIView *lv) {
    STEP("COIPass");
    if (!gLists) gLists = [NSHashTable weakObjectsHashTable];
    if (lv) [gLists addObject:lv];
    if (!gOverlay || gInPass || !lv || !COIIsRootPage(lv)) return;
    gInPass = YES;
    @try {
        COIGeo *g = nil;
        NSArray<COIPlace *> *plan = COIPlan(lv, &g);
        if (!plan || !g) {
            static const char *last = NULL;
            if (gWhy && !strcmp(gWhy, "widget view not created yet")) {
                __weak UIView *wl = lv;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    UIView *l = wl; if (l && l.window) COIPass(l);
                });
            }
            if (last != gWhy) { last = gWhy; Note(@"overlay", [NSString stringWithFormat:@"no plan: %s", gWhy]); COILog([NSString stringWithFormat:@"no plan: %s (page %@ %.0fx%.0f)", gWhy, NSStringFromClass([lv class]), lv.bounds.size.width, lv.bounds.size.height]); }
            gInPass = NO; return;
        }
        if (isnan(g.badgeDx)) {   // learn where SpringBoard puts a badge relative to a normal icon image
            for (COIPlace *p in plan) {
                if (p.cls > 1 || objc_getAssociatedObject(p.v, kSpanKey)) continue;
                UIView *bd = COIBadgeOf(p.v), *im0 = COIImg(p.v);
                if (!bd || !im0) continue;
                CGSize ns = COINativeSize(p.v);
                if (fabs(p.v.bounds.size.width - ns.width) > 1) continue;
                g.badgeDx = bd.center.x - (g.ix + g.iw);
                g.badgeDy = bd.center.y - g.iy;
                break;
            }
        }
        {
            static NSString *lastSig = nil;
            NSMutableString *sig = [NSMutableString string];
            NSUInteger stretched = 0;
            for (COIPlace *p in plan) {
                if (p.cls > 1) { stretched++; [sig appendFormat:@"%@:%ld,%ld,%ld,%ld ", IconKey([(SBIconView *)p.v icon]), (long)p.c, (long)p.r, (long)p.w, (long)p.h]; }
            }
            NSString *full = [NSString stringWithFormat:@"%p %@", lv, sig];
            if (!lastSig || ![lastSig isEqualToString:full]) {
                lastSig = full;
                COIDiag([NSString stringWithFormat:@"PASS lv=%p %.0fx%.0f views=%lu stretched=%lu good=%d %@", lv,
                         lv.bounds.size.width, lv.bounds.size.height, (unsigned long)plan.count, (unsigned long)stretched,
                         g == gGoodGeo, sig]);
                if (stretched) COISnapshotSoon(@"pass", 2.0);
            }
        }
        // A page without any stretched icon is SpringBoard's business: our own packing may differ from its
        // layout around widgets, so pinning plain icons there made them jump away from their places.
        {
            BOOL any = NO;
            for (COIPlace *p in plan) if (p.cls > 1) { any = YES; break; }
            if (!any) {
                Class ivc3 = NSClassFromString(@"SBIconView");
                for (UIView *s in lv.subviews) {
                    if (![s isKindOfClass:ivc3]) continue;
                    if (!objc_getAssociatedObject(s, kPinKey) && !objc_getAssociatedObject(s, kSpanKey)) continue;
                    objc_setAssociatedObject(s, kPinKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    objc_setAssociatedObject(s, kSpanKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    NSValue *sc = objc_getAssociatedObject(s, kShadowCKey), *ss = objc_getAssociatedObject(s, kShadowSKey);
                    if (ss) s.bounds = CGRectMake(0, 0, ss.CGSizeValue.width, ss.CGSizeValue.height);
                    if (sc) s.center = sc.CGPointValue;
                    [s setNeedsLayout];
                }
                gInPass = NO; return;
            }
        }
        // views that are not part of the plan (reused views, other lists) go back to what SpringBoard wanted
        {
            NSMutableSet *inPlan = [NSMutableSet set];
            for (COIPlace *p in plan) [inPlan addObject:[NSValue valueWithNonretainedObject:p.v]];
            Class ivc2 = NSClassFromString(@"SBIconView");
            for (UIView *s in lv.subviews) {
                if (![s isKindOfClass:ivc2] || [inPlan containsObject:[NSValue valueWithNonretainedObject:s]]) continue;
                if (!objc_getAssociatedObject(s, kPinKey) && !objc_getAssociatedObject(s, kSpanKey)) continue;
                objc_setAssociatedObject(s, kPinKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(s, kSpanKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                NSValue *sc = objc_getAssociatedObject(s, kShadowCKey), *ss = objc_getAssociatedObject(s, kShadowSKey);
                if (ss) s.bounds = CGRectMake(0, 0, ss.CGSizeValue.width, ss.CGSizeValue.height);
                if (sc) s.center = sc.CGPointValue;
                [s setNeedsLayout];
            }
        }
        for (COIPlace *p in plan) {
            UIView *v = p.v;
            CGFloat W = g.cw + (p.w - 1) * g.px, H = g.ch + (p.h - 1) * g.py;
            CGPoint ctr = CGPointMake(g.x0 + p.c * g.px + (p.w - 1) * g.px / 2,
                                      g.y0 + p.r * g.py + (p.h - 1) * g.py / 2);
            COIPin *pin = [COIPin new];
            pin.c = ctr; pin.s = CGSizeMake(W, H); pin.lv = lv; pin.icon = [(SBIconView *)v icon];
            objc_setAssociatedObject(v, kPinKey, pin, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (fabs(v.bounds.size.width - W) > 0.5 || fabs(v.bounds.size.height - H) > 0.5)
                v.bounds = CGRectMake(0, 0, W, H);
            if (hypot(v.center.x - ctr.x, v.center.y - ctr.y) > 0.5) v.center = ctr;
            if (p.cls > 1) {
                CGRect r = CGRectMake(g.ix, g.iy, g.iw + (p.w - 1) * g.px, g.ih + (p.h - 1) * g.py);
                objc_setAssociatedObject(v, kSpanKey, @(p.cls), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(v, kIconKey, [NSValue valueWithNonretainedObject:[(SBIconView *)v icon]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(v, kCellKey, [NSValue valueWithCGSize:CGSizeMake(g.cw, g.ch)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(v, kRectKey, [NSValue valueWithCGRect:r], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(v, kLabelKey, isnan(g.labelGap) ? nil : @(CGRectGetMaxY(r) + g.labelGap),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(v, kBadgeKey, isnan(g.badgeDx) ? nil :
                    [NSValue valueWithCGPoint:CGPointMake(CGRectGetMaxX(r) + g.badgeDx, CGRectGetMinY(r) + g.badgeDy)],
                    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            } else {
                objc_setAssociatedObject(v, kSpanKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            [v setNeedsLayout];
        }
    } @catch (NSException *e) {
        Note(@"overlay", [NSString stringWithFormat:@"exception %@", e.name]);
    }
    gInPass = NO;
}

// SpringBoard moved something: re-pack on the next run loop turn (coalesced per page).
static void COISchedule(UIView *lv) {
    if (!gOverlay || !lv || ![lv isKindOfClass:NSClassFromString(@"SBIconListView")]) return;
    if ([objc_getAssociatedObject(lv, kPendingKey) boolValue]) return;
    objc_setAssociatedObject(lv, kPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *wl = lv;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *l = wl;
        if (!l) return;
        objc_setAssociatedObject(l, kPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        COIPass(l);
    });
}

// An icon view that SpringBoard (re)attached or reused without us noticing: pack the page again.
static void COIEnsure(UIView *iv) {
    UIView *sv = iv.superview;
    if (!gOverlay || !sv || !gSizeMap.count || ![sv isKindOfClass:NSClassFromString(@"SBIconListView")]) return;
    if (COIPinFor(iv)) return;
    COISchedule(sv);
}

// An icon whose saved size is bigger than 1x1 appears (page created / unlock / reuse): place it right away,
// not one run-loop turn later, otherwise it flashes at its native position.
static void COIPass(UIView *lv);
static void COIEarly(UIView *iv) {
    UIView *sv = iv.superview;
    if (!gOverlay || gInPass || !sv || !gSizeMap.count || ![sv isKindOfClass:NSClassFromString(@"SBIconListView")]) return;
    id icon = [(SBIconView *)iv icon];
    if (!icon || COIClassOfIcon(icon) <= 1 || COIPinFor(iv)) return;
    COIPass(sv);
}


static NSString *COIRect(CGRect r) { return [NSString stringWithFormat:@"(%.1f,%.1f %.1fx%.1f)", r.origin.x, r.origin.y, r.size.width, r.size.height]; }
static NSString *COIPt(CGPoint p) { return [NSString stringWithFormat:@"(%.1f,%.1f)", p.x, p.y]; }

static void COISnapshot(NSString *reason) {
    NSMutableString *o = [NSMutableString string];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    [o appendFormat:@"=== snapshot '%@' %@  v0.8.2 overlay=%d editing=%d ===\n", reason, [df stringFromDate:[NSDate date]], gOverlay, gEditing];
    [o appendFormat:@"screen %@ scale %.0f\n", COIRect([UIScreen mainScreen].bounds), [UIScreen mainScreen].scale];
    [o appendFormat:@"badges hidden by hook: %lu times\n", (unsigned long)gBadgeKills];
    if (gGoodGeo)
        [o appendFormat:@"GOOD GEO px=%.1f py=%.1f x0=%.1f y0=%.1f cw=%.1f ch=%.1f iw=%.1f ih=%.1f ix=%.1f iy=%.1f cols=%ld rows=%ld badge=(%.1f,%.1f) labelGap=%.1f\n",
         gGoodGeo.px, gGoodGeo.py, gGoodGeo.x0, gGoodGeo.y0, gGoodGeo.cw, gGoodGeo.ch, gGoodGeo.iw, gGoodGeo.ih,
         gGoodGeo.ix, gGoodGeo.iy, (long)gGoodGeo.cols, (long)gGoodGeo.rows, gGoodGeo.badgeDx, gGoodGeo.badgeDy, gGoodGeo.labelGap];
    else [o appendString:@"GOOD GEO: none yet\n"];
    [o appendFormat:@"sizes map: %@\n", gSizeMap ?: @{}];
    Class ivc = NSClassFromString(@"SBIconView");
    NSUInteger n = 0;
    for (UIView *lv in gLists.allObjects) {
        n++;
        id folder = Call0(Call0(lv, @"model"), @"folder");
        NSArray *icons = Call0(Call0(lv, @"model"), @"icons");
        UIWindow *w = lv.window;
        [o appendFormat:@"\n-- list %p %@ frame=%@ bounds=%@ hidden=%d alpha=%.2f inWindow=%d super=%@ folder=%@ modelIcons=%lu root=%d\n",
         lv, NSStringFromClass([lv class]), COIRect(lv.frame), COIRect(lv.bounds), lv.hidden, lv.alpha, w != nil,
         NSStringFromClass([lv.superview class]), NSStringFromClass([folder class]),
         (unsigned long)([icons isKindOfClass:[NSArray class]] ? icons.count : 0), COIIsRootPage(lv)];
        if (w) [o appendFormat:@"   on screen rect=%@\n", COIRect([lv convertRect:lv.bounds toView:nil])];
        COIGeo *g = objc_getAssociatedObject(lv, kGeoKey);
        [o appendFormat:@"   geo: %@\n", g ? (g == gGoodGeo ? @"good" : @"own") : @"none"];
        for (UIView *v in lv.subviews) {
            if (![v isKindOfClass:ivc]) continue;
            id icon = [(SBIconView *)v icon];
            NSValue *sc = objc_getAssociatedObject(v, kShadowCKey), *ss = objc_getAssociatedObject(v, kShadowSKey);
            COIPin *pin = objc_getAssociatedObject(v, kPinKey);
            NSNumber *span = objc_getAssociatedObject(v, kSpanKey);
            UIView *img = COIImg(v), *big = [v viewWithTag:kBigTag], *bd = COIBadgeOf(v);
            [o appendFormat:@"   %-34@ %@ center=%@ bounds=%@ hid=%d a=%.2f native=%@/%@ pin=%@/%@ pinOK=%d span=%@ map=%lu img=%@ imgA=%.1f big=%@ badge=%@\n",
             IconKey(icon) ?: NSStringFromClass([icon class]), [icon isKindOfClass:NSClassFromString(@"SBFolderIcon")] ? @"F" : ([icon isKindOfClass:NSClassFromString(@"SBApplicationIcon")] ? @"A" : @"W"),
             COIPt(v.center), COIRect(v.bounds), v.hidden, v.alpha,
             sc ? COIPt(sc.CGPointValue) : @"-", ss ? NSStringFromCGSize(ss.CGSizeValue) : @"-",
             pin ? COIPt(pin.c) : @"-", pin ? NSStringFromCGSize(pin.s) : @"-", COIPinFor(v) != nil,
             span ?: @"-", (unsigned long)COIClassOfIcon(icon),
             img ? COIRect(img.frame) : @"-", img ? img.alpha : -1.0, big ? COIRect(big.frame) : @"-", bd ? COIPt(bd.center) : @"-"];
        }
    }
    [o appendFormat:@"\nlists seen: %lu\n", (unsigned long)n];
    NSString *file = [NSString stringWithFormat:@"%@/snapshot_%@.txt", kDebugDir, reason];
    [[NSFileManager defaultManager] createDirectoryAtPath:kDebugDir withIntermediateDirectories:YES attributes:nil error:nil];
    [o writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    COIDiag([NSString stringWithFormat:@"snapshot '%@' written (%lu lists)", reason, (unsigned long)n]);
}

static void COISnapshotSoon(NSString *reason, double delay) {
    static NSMutableDictionary *last = nil;
    if (!last) last = [NSMutableDictionary dictionary];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - [last[reason] doubleValue] < 4.0) return;
    last[reason] = @(now);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ COISnapshot(reason); });
}

static void DumpDiagnostics(void);

// One file with everything: /var/mobile/Library/ColorOSIcons/report.txt (+ copy in Files -> Downloads).
static void COIBuildReport(void) {
    COIDiagFlush();
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableString *r = [NSMutableString stringWithString:@"##### ColorOSIcons report v0.8.2 #####\n"];
    NSArray *names = @[@"debug.txt", @"diag.txt", @"snapshot_manual.txt", @"snapshot_unlock.txt", @"snapshot_unlock_late.txt",
                       @"snapshot_pass.txt", @"snapshot_start.txt", @"snapshot_folderopen.txt", @"overlay.txt",
                       @"crash_saved.txt", @"crash.txt", @".disabled"];
    for (NSString *nm in names) {
        NSString *p = [kDebugDir stringByAppendingFormat:@"/%@", nm];
        NSString *s = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
        if (!s.length) continue;
        if ([nm isEqualToString:@"debug.txt"] && s.length > 6000) s = [s substringToIndex:6000];   // method dumps are long
        [r appendFormat:@"\n\n########## %@ ##########\n%@", nm, s];
    }
    NSString *out = [kDebugDir stringByAppendingString:@"/report.txt"];
    [r writeToFile:out atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *dl = @"/var/mobile/Media/Downloads";
    [fm createDirectoryAtPath:dl withIntermediateDirectories:YES attributes:nil error:nil];
    [r writeToFile:[dl stringByAppendingString:@"/ColorOSIcons-report.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static UIImage *COIBigImage(id icon, CGSize size) {
    STEP("COIBigImage");
    static NSCache *cache; static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSString *key = [NSString stringWithFormat:@"%@|%.0fx%.0f|%d|%d|%d", IconKey(icon), size.width, size.height,
                     IsDark(), gRestyleOthers, gRestyleOthers];
    UIImage *c = [cache objectForKey:key];
    if (c) return c;
    CGFloat side = MIN(size.width, size.height), scale = [UIScreen mainScreen].scale;
    SBIconImageInfo sq = { CGSizeMake(side, side), scale, side * 0.225 };
    SBIconImageInfo info = { size, scale, side * 0.225 };
    UIImage *src = nil;
    SEL us = @selector(unmaskedIconImageWithInfo:);
    if ([icon respondsToSelector:us]) src = ((UIImage *(*)(id, SEL, SBIconImageInfo))objc_msgSend)(icon, us, sq);
    UIImage *out = src ? ComposeNonSquare(src, info, YES) : nil;
    if (!out) {
        // Native code only knows a few cached sizes: ask for the standard ones, the picture is scaled by the image view.
        CGFloat std = gGoodGeo ? gGoodGeo.iw : 60;
        CGFloat tries[3] = { 60, std, 120 };
        for (int i = 0; i < 3 && !out; i++) {
            SBIconImageInfo ti = { CGSizeMake(tries[i], tries[i]), scale, tries[i] * 0.225 };
            SEL ws = @selector(iconImageWithInfo:);
            if ([icon respondsToSelector:us]) {
                UIImage *u = ((UIImage *(*)(id, SEL, SBIconImageInfo))objc_msgSend)(icon, us, ti);
                if (u) out = ComposeNonSquare(u, info, YES);
            }
            if (!out && [icon respondsToSelector:ws]) out = ((UIImage *(*)(id, SEL, SBIconImageInfo))objc_msgSend)(icon, ws, ti);
        }
    }
    if (out) [cache setObject:out forKey:key];
    return out;
}

// Called after SBIconView laid itself out: stretch the picture (and move the label) to the planned rect.
static NSArray *COIFolderApps(id folderIcon, NSUInteger n) {
    id folder = Call0(folderIcon, @"folder");
    NSArray *lists = Call0(folder, @"lists");
    id list = [lists isKindOfClass:[NSArray class]] ? lists.firstObject : nil;
    NSArray *icons = Call0(list, @"icons");
    NSMutableArray *out = [NSMutableArray array];
    Class ac = NSClassFromString(@"SBApplicationIcon");
    if (![icons isKindOfClass:[NSArray class]]) return out;
    for (id ic in icons) {
        if ([ic isKindOfClass:ac]) [out addObject:ic];
        if (out.count >= n) break;
    }
    return out;
}

// Android-style stretched folder: glass tile + the first 3 (wide / tall) or 9 (big) apps, drawn by us.
static UIView *COIFolderOverlay(id folderIcon, CGSize size, NSUInteger cls, UIView *existing) {
    NSArray *apps = COIFolderApps(folderIcon, cls == 4 ? 9 : 3);
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%.0fx%.0f %lu %d", size.width, size.height,
                            (unsigned long)cls, IsDark()];
    for (id a in apps) [sig appendFormat:@" %@", IconKey(a)];
    if (existing && [objc_getAssociatedObject(existing, kSigKey) isEqual:sig]) return existing;
    [existing removeFromSuperview];

    CGFloat W = size.width, H = size.height;
    UIView *c = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, H)];
    c.tag = kBigTag;
    c.userInteractionEnabled = NO;
    UIVisualEffectView *bg = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:IsDark() ? UIBlurEffectStyleSystemThinMaterialDark : UIBlurEffectStyleSystemThinMaterialLight]];
    bg.frame = c.bounds;
    bg.layer.cornerRadius = COITileRadius(size);
    bg.layer.cornerCurve = kCACornerCurveContinuous;
    bg.clipsToBounds = YES;
    [c addSubview:bg];

    CGFloat scale = [UIScreen mainScreen].scale;
    for (NSUInteger k = 0; k < apps.count; k++) {
        id ic = apps[k];
        CGFloat side, x, y;
        if (cls == 2) {
            side = MIN(H * 0.6, W / 3 * 0.82);
            CGFloat gap = (W - 3 * side) / 4;
            x = gap + k * (side + gap); y = (H - side) / 2;
        } else if (cls == 3) {
            side = MIN(W * 0.6, H / 3 * 0.82);
            CGFloat gap = (H - 3 * side) / 4;
            x = (W - side) / 2; y = gap + k * (side + gap);
        } else {
            CGFloat m = MIN(W, H);
            side = m * 0.26;
            CGFloat gap = (m - 3 * side) / 4;
            CGFloat ox = (W - 3 * side - 2 * gap) / 2, oy = (H - 3 * side - 2 * gap) / 2;
            x = ox + (k % 3) * (side + gap); y = oy + (k / 3) * (side + gap);
        }
        UIImage *im = nil;
        SEL s = @selector(iconImageWithInfo:);
        if ([ic respondsToSelector:s]) {
            SBIconImageInfo info = { CGSizeMake(side, side), scale, side * 0.225 };
            im = ((UIImage *(*)(id, SEL, SBIconImageInfo))objc_msgSend)(ic, s, info);
        }
        if (!im) im = COIBigImage(ic, CGSizeMake(side, side));   // native returns nil for sizes it has not cached
        UIImageView *iv = [[UIImageView alloc] initWithImage:im];
        iv.frame = CGRectMake(x, y, side, side);
        iv.contentMode = UIViewContentModeScaleAspectFit;
        if (!im) {
            iv.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.5];
            iv.layer.cornerRadius = side * 0.225;
            COILog([NSString stringWithFormat:@"folder mini %lu has no image (%@)", (unsigned long)k, IconKey(ic)]);
        }
        objc_setAssociatedObject(iv, @selector(coiMini), ic, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [c addSubview:iv];
    }
    COILog([NSString stringWithFormat:@"folder overlay cls=%lu size=%.0fx%.0f apps=%lu", (unsigned long)cls, W, H, (unsigned long)apps.count]);
    objc_setAssociatedObject(c, kSigKey, sig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return c;
}

// Called after SBIconView laid itself out: put our picture (and label) into the planned rect.
static void COIApplyView(UIView *iv) {
    STEP("COIApplyView");
    if (!gOverlay) return;
    @try {
        NSNumber *cls = objc_getAssociatedObject(iv, kSpanKey);
        if (cls) {
            id cur = [(SBIconView *)iv icon];
            NSValue *owner = objc_getAssociatedObject(iv, kIconKey);
            if (!cur || owner.nonretainedObjectValue != cur || COIClassOfIcon(cur) != cls.unsignedIntegerValue) {
                COIDiag([NSString stringWithFormat:@"STALE clear view=%p icon=%@ owner=%d cls=%lu map=%lu", iv, IconKey(cur),
                         owner.nonretainedObjectValue == cur, (unsigned long)cls.unsignedIntegerValue,
                         (unsigned long)(cur ? COIClassOfIcon(cur) : 0)]);
                objc_setAssociatedObject(iv, kSpanKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(iv, kPinKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                NSValue *ss = objc_getAssociatedObject(iv, kShadowSKey);
                if (ss) iv.bounds = CGRectMake(0, 0, ss.CGSizeValue.width, ss.CGSizeValue.height);
                cls = nil;
            }
        }
        UIView *img = COIImg(iv);
        if (![img isKindOfClass:[UIView class]]) return;
        UIView *big = [iv viewWithTag:kBigTag];
        BOOL hid = [objc_getAssociatedObject(iv, kHidKey) boolValue];
        if (!cls) {
            if (big) [big removeFromSuperview];
            if (hid) { img.alpha = 1; objc_setAssociatedObject(iv, kHidKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            return;
        }
        CGRect r = [objc_getAssociatedObject(iv, kRectKey) CGRectValue];
        img.bounds = CGRectMake(0, 0, r.size.width, r.size.height);
        img.center = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
        id icon = [(SBIconView *)iv icon];
        CGFloat sc = gEnabled ? gIconScale : 1.0;
        CGAffineTransform st = fabs(sc - 1.0) < 0.01 ? CGAffineTransformIdentity : CGAffineTransformMakeScale(sc, sc);
        UIView *nb = nil;
        if ([icon isKindOfClass:NSClassFromString(@"SBApplicationIcon")]) {
            UIImage *bi = COIBigImage(icon, r.size);
            if (bi) {
                UIImageView *iw = [big isKindOfClass:[UIImageView class]] ? (UIImageView *)big : nil;
                if (!iw) { [big removeFromSuperview]; iw = [[UIImageView alloc] init]; iw.tag = kBigTag; iw.userInteractionEnabled = NO; }
                iw.image = bi;
                nb = iw;
            }
        } else {
            UIView *ex = [big isKindOfClass:[UIImageView class]] ? nil : big;
            if (!ex) [big removeFromSuperview];
            nb = COIFolderOverlay(icon, r.size, cls.unsignedIntegerValue, ex);
        }
        if (nb) {
            if (nb.superview != iv) [iv insertSubview:nb aboveSubview:img];
            nb.bounds = CGRectMake(0, 0, r.size.width, r.size.height);
            nb.center = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
            nb.transform = st;
            img.alpha = 0;
            objc_setAssociatedObject(iv, kHidKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            if (big) [big removeFromSuperview];
            if (hid) { img.alpha = 1; objc_setAssociatedObject(iv, kHidKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        }
        NSNumber *ly = objc_getAssociatedObject(iv, kLabelKey);
        UIView *lab = ly ? COILabelOf(iv) : nil;
        if (lab) lab.center = CGPointMake(lab.center.x, ly.doubleValue);
        NSValue *bp = objc_getAssociatedObject(iv, kBadgeKey);
        UIView *bd = bp ? COIBadgeOf(iv) : nil;
        if (bd) { bd.center = bp.CGPointValue; [iv bringSubviewToFront:bd]; }
    } @catch (NSException *e) {
        Note(@"overlay", [NSString stringWithFormat:@"apply exception %@", e.name]);
    }
}

static void COIToast(UIView *host, NSString *text) {
    UILabel *l = [[UILabel alloc] init];
    l.text = [NSString stringWithFormat:@"  %@  ", text];
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    l.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75];
    l.layer.cornerRadius = 14;
    l.clipsToBounds = YES;
    [l sizeToFit];
    l.bounds = CGRectMake(0, 0, l.bounds.size.width, 30);
    l.center = CGPointMake(CGRectGetMidX(host.bounds), 60);
    l.alpha = 0;
    [host addSubview:l];
    [UIView animateWithDuration:0.2 animations:^{ l.alpha = 1; } completion:^(BOOL f) {
        [UIView animateWithDuration:0.3 delay:1.6 options:0 animations:^{ l.alpha = 0; }
                         completion:^(BOOL f2) { [l removeFromSuperview]; }];
    }];
}

static void COICommitSize(UIView *iv, UIView *lv, NSUInteger cls, NSUInteger startCls) {
    STEP("COICommitSize");
    id icon = [(SBIconView *)iv icon];
    NSString *key = IconKey(icon);
    if (!key) return;
    SaveSize(key, cls);
    COIReloadSizes();
    if (!COIPlan(lv, NULL)) {
        SaveSize(key, startCls);
        COIReloadSizes();
        [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeError];
        COIToast(lv, @"На странице нет места");
        Note(@"resize", @"no room on this page");
        return;
    }
    Note(@"resize", [NSString stringWithFormat:@"%@ -> %lu (overlay)", key, (unsigned long)cls]);
    Class ivc = NSClassFromString(@"SBIconView");
    [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.2
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        COIPass(lv);
        for (UIView *s in lv.subviews)
            if ([s isKindOfClass:ivc]) { [s setNeedsLayout]; [s layoutIfNeeded]; }
    } completion:nil];
}

static CGSize COIClassSize(UIView *lv, NSUInteger c) {
    if (gOverlay) {
        COIGeo *g = objc_getAssociatedObject(lv, kGeoKey);
        if (!g) { COIPlan(lv, &g); }
        if (!g) return CGSizeZero;
        COISpan sp = COISpanForClass(c);
        return CGSizeMake(g.iw + (sp.w - 1) * g.px, g.ih + (sp.h - 1) * g.py);
    }
    SEL s = @selector(iconImageInfoForGridSizeClass:);
    if (![lv respondsToSelector:s]) return CGSizeZero;
    SBIconImageInfo i = ((SBIconImageInfo (*)(id, SEL, NSUInteger))objc_msgSend)(lv, s, c);
    return i.size;
}

// Scale about the center, but keep the top-left corner of the icon where it is.
static CGAffineTransform COIStretch(CGSize base, CGFloat sx, CGFloat sy) {
    CGAffineTransform t = CGAffineTransformMakeScale(sx, sy);
    t.tx = (sx - 1) * base.width / 2;
    t.ty = (sy - 1) * base.height / 2;
    return t;
}

// Translucent frame that shows which size the icon will snap to; its path springs between sizes.
static void COISetOutline(UIView *lv, CGRect r, BOOL animated) {
    if (!gOutline) {
        gOutline = [CAShapeLayer layer];
        gOutline.fillColor = [UIColor colorWithWhite:1 alpha:0.10].CGColor;
        gOutline.strokeColor = [UIColor colorWithWhite:1 alpha:0.9].CGColor;
        gOutline.lineWidth = 2;
        gOutline.zPosition = 5;
        [lv.layer addSublayer:gOutline];
    }
    gOutline.frame = lv.bounds;
    CGFloat R = COITileRadius(r.size);
    CGPathRef p = CGPathCreateWithRoundedRect(r, R, R, NULL);
    if (animated && gOutline.path) {
        CASpringAnimation *a = [CASpringAnimation animationWithKeyPath:@"path"];
        a.fromValue = (__bridge id)gOutline.path;
        a.toValue = (__bridge id)p;
        a.mass = 1; a.stiffness = 300; a.damping = 22;
        a.duration = a.settlingDuration;
        [gOutline addAnimation:a forKey:@"coi.path"];
    }
    gOutline.path = p;
    CGPathRelease(p);
}

static void HandleResizeGesture(UIView *handle, UILongPressGestureRecognizer *g);

@interface COIHandle : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIView *iconView;
@property (nonatomic, strong) CAShapeLayer *arc;
@property (nonatomic, assign) CGFloat tileRadius;
- (void)redrawArc;
@end

@implementation COIHandle

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        _arc = [CAShapeLayer layer];
        _arc.fillColor = nil;
        _arc.strokeColor = [UIColor whiteColor].CGColor;
        _arc.lineCap = kCALineCapRound;
        _arc.lineJoin = kCALineJoinRound;
        _arc.shadowColor = [UIColor blackColor].CGColor;
        _arc.shadowOpacity = 0.35f;
        _arc.shadowRadius = 2.5f;
        _arc.shadowOffset = CGSizeMake(0, 1);
        [self.layer addSublayer:_arc];

        // Zero-delay long press = "touch down and track", so it wins against scrolling and the icon-drag lift.
        UILongPressGestureRecognizer *g = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(pressed:)];
        g.minimumPressDuration = 0;
        g.allowableMovement = CGFLOAT_MAX;
        g.delegate = self;
        [self addGestureRecognizer:g];
    }
    return self;
}

// White quarter-circle arc hugging the bottom-right corner of the tile (concentric with its corner),
// round caps, short straight tails - same shape as the resize mark on the lock-screen clock widget.
- (void)redrawArc {
    CGFloat side = self.bounds.size.width;
    CGFloat R = COIClamp(_tileRadius, 8, side - 4);
    CGFloat sw = R > 20 ? 4.5 : 3.5;
    CGFloat r = MAX(R - (sw / 2 + 2.5), 5);
    CGPoint c = CGPointMake(side - R, side - R);
    CGFloat tail = MIN(5 + R * 0.15, R * 0.6);
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(c.x + r, c.y - tail)];
    [p addLineToPoint:CGPointMake(c.x + r, c.y)];
    [p addArcWithCenter:c radius:r startAngle:0 endAngle:(CGFloat)M_PI_2 clockwise:YES];
    [p addLineToPoint:CGPointMake(c.x - tail, c.y + r)];
    _arc.lineWidth = sw;
    _arc.frame = self.bounds;
    _arc.path = p.CGPath;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g { return gResizeActive; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)o { return NO; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)o { return YES; }
- (void)pressed:(UILongPressGestureRecognizer *)g { HandleResizeGesture(self, g); }

@end

static void HandleResizeGesture(UIView *handle, UILongPressGestureRecognizer *g) {
    STEP("HandleResizeGesture");
    COIHandle *h = (COIHandle *)handle;
    UIView *iv = h.iconView;
    UIView *lv = iv ? COIListViewOf(iv) : nil;
    UIView *img = iv ? COIImg(iv) : nil;
    if (!lv || ![img isKindOfClass:[UIView class]]) { g.enabled = NO; g.enabled = YES; return; }

    switch (g.state) {
        case UIGestureRecognizerStateBegan: {
            if (gDragView) return;
            for (NSUInteger c = 1; c <= 4; c++) gSizes[c] = COIClassSize(lv, c);
            if (gSizes[1].width < 8 || gSizes[4].width <= gSizes[1].width + 1 ||
                gSizes[4].height <= gSizes[1].height + 1) {
                Note(@"drag", @"bad class sizes");
                g.enabled = NO; g.enabled = YES;
                return;
            }
            gDragView = iv;
            gDragStart = [g locationInView:lv];
            id icon = [(SBIconView *)iv icon];
            gDragStartClass = gOverlay ? COIClassOfIcon(icon) : (NSUInteger)COIClamp((CGFloat)UIntCall(icon, @selector(gridSizeClass)), 1, 4);
            { UIView *bg = [iv viewWithTag:kBigTag]; gDragVis = bg ?: img; }
            gDragClass = gDragStartClass;
            COIDiag([NSString stringWithFormat:@"DRAG begin %@ startCls=%lu sizes=%@ %@ %@ %@", IconKey(icon), (unsigned long)gDragStartClass,
                     NSStringFromCGSize(gSizes[1]), NSStringFromCGSize(gSizes[2]), NSStringFromCGSize(gSizes[3]), NSStringFromCGSize(gSizes[4])]);
            gDragBase = [iv convertRect:img.bounds fromView:img];
            UIView *p = lv;
            while (p && ![p isKindOfClass:[UIScrollView class]]) p = p.superview;
            gDragScroll = (UIScrollView *)p;
            gDragScrollWas = gDragScroll.scrollEnabled;
            gDragScroll.scrollEnabled = NO;
            [lv bringSubviewToFront:iv];
            gTick = [[UISelectionFeedbackGenerator alloc] init];
            [gTick prepare];
            CGRect b0 = [iv convertRect:gDragBase toView:lv];
            COISetOutline(lv, CGRectMake(b0.origin.x, b0.origin.y, gSizes[gDragClass].width, gSizes[gDragClass].height), NO);
            [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.6 initialSpringVelocity:0.5
                                options:UIViewAnimationOptionAllowUserInteraction
                             animations:^{ h.transform = CGAffineTransformMakeScale(1.2, 1.2); } completion:nil];
        } break;

        case UIGestureRecognizerStateChanged: {
            if (gDragView != iv) return;
            CGPoint pt = [g locationInView:lv];
            CGSize s0 = gDragBase.size;
            CGFloat w = COIClamp(s0.width + (pt.x - gDragStart.x), gSizes[1].width, gSizes[4].width);
            CGFloat hh = COIClamp(s0.height + (pt.y - gDragStart.y), gSizes[1].height, gSizes[4].height);
            (gDragVis ?: img).transform = COIStretch(s0, w / s0.width, hh / s0.height);     // live stretch follows the finger
            CGFloat side = h.bounds.size.width;
            h.center = CGPointMake(gDragBase.origin.x + w - side / 2, gDragBase.origin.y + hh - side / 2);

            BOOL wide = w > (gSizes[1].width + gSizes[4].width) / 2;
            BOOL tall = hh > (gSizes[1].height + gSizes[4].height) / 2;
            NSUInteger cls = COIClassForSpan(wide, tall);
            if (cls != gDragClass) {
                gDragClass = cls;
                [gTick selectionChanged];
                [gTick prepare];
                CGRect b0 = [iv convertRect:gDragBase toView:lv];
                COISetOutline(lv, CGRectMake(b0.origin.x, b0.origin.y, gSizes[cls].width, gSizes[cls].height), YES);
            }
        } break;

        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            if (gDragView != iv) return;
            BOOL commit = (g.state == UIGestureRecognizerStateEnded);
            NSUInteger cls = commit ? gDragClass : gDragStartClass;
            NSUInteger startCls = gDragStartClass;
            COIDiag([NSString stringWithFormat:@"DRAG end %@ commit=%d %lu -> %lu", IconKey([(SBIconView *)iv icon]), commit, (unsigned long)startCls, (unsigned long)cls]);
            CGRect base = gDragBase;
            CGSize target = gSizes[cls];
            UIView *vis = gDragVis ?: img;
            CGFloat side = h.bounds.size.width;
            CGAffineTransform tt = COIStretch(base.size, target.width / base.size.width, target.height / base.size.height);
            CAShapeLayer *outline = gOutline;
            gOutline = nil;
            UIScrollView *sv = gDragScroll;
            BOOL svWas = gDragScrollWas;
            gTick = nil;
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];

            CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fade.fromValue = @1; fade.toValue = @0; fade.duration = 0.35;
            outline.opacity = 0;
            [outline addAnimation:fade forKey:@"coi.fade"];

            // 1) spring the stretched icon to the exact snapped size
            [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.68 initialSpringVelocity:0.5
                                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                vis.transform = tt;
                h.transform = CGAffineTransformIdentity;
                h.center = CGPointMake(base.origin.x + target.width - side / 2, base.origin.y + target.height - side / 2);
            } completion:^(BOOL fin) {
                // 2) swap the stretched picture for the real icon of the new size (cross-fade through a snapshot)
                UIView *snap = [vis snapshotViewAfterScreenUpdates:NO];
                if (snap) {
                    snap.bounds = vis.bounds;
                    snap.center = vis.center;
                    snap.transform = vis.transform;
                    [iv insertSubview:snap aboveSubview:vis];
                }
                vis.transform = CGAffineTransformIdentity;
                if (cls != startCls) { if (gOverlay) COICommitSize(iv, lv, cls, startCls); else ResizeIconView(iv, cls); }
                [UIView animateWithDuration:0.3 delay:0.05
                                    options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                                 animations:^{ snap.alpha = 0; }
                                 completion:^(BOOL f2) {
                    [snap removeFromSuperview];
                    [outline removeFromSuperlayer];
                    sv.scrollEnabled = svWas;
                    gDragView = nil;
                    RefreshIconViews(iv);
                }];
            }];
        } break;

        default: break;
    }
}

static void UpdateHandle(UIView *iv) {
    STEP("UpdateHandle");
    COIHandle *h = (COIHandle *)[iv viewWithTag:kHandleTag];
    id icon = [(SBIconView *)iv icon];
    BOOL ed = gEditing;
    if (!ed && gResizeActive) {
        UIView *l0 = COIListViewOf(iv);
        if ([l0 respondsToSelector:@selector(isEditing)]) ed = ((BOOL (*)(id, SEL))objc_msgSend)(l0, @selector(isEditing));
    }
    BOOL ok = gResizeActive && ed && icon &&
              ([icon isKindOfClass:NSClassFromString(@"SBApplicationIcon")] ||
               [icon isKindOfClass:NSClassFromString(@"SBFolderIcon")]);
    UIView *lv = ok ? COIListViewOf(iv) : nil;
    if (ok) {
        if (!lv || [NSStringFromClass([lv class]) containsString:@"Dock"]) {
            ok = NO;
        } else {
            id folder = Call0(Call0(lv, @"model"), @"folder");
            if (folder && ![NSStringFromClass([folder class]) containsString:@"Root"]) ok = NO;
        }
    }
    if (!ok) { if (h && !h.hidden && gDragView != iv) h.hidden = YES; return; }

    UIView *img = COIImg(iv);
    if (![img isKindOfClass:[UIView class]]) return;
    if (gDragView == iv) return;                       // the drag moves the handle itself
    if (!h) {
        h = [[COIHandle alloc] initWithFrame:CGRectMake(0, 0, 36, 36)];
        h.tag = kHandleTag;
        h.iconView = iv;
        h.hidden = YES;
        [iv addSubview:h];
    }
    CGRect f = [iv convertRect:img.bounds fromView:img];
    CGFloat R = COITileRadius(f.size);
    CGFloat side = MIN(MAX(36.0, R + 14.0), 56.0);
    h.bounds = CGRectMake(0, 0, side, side);
    h.center = CGPointMake(CGRectGetMaxX(f) - side / 2, CGRectGetMaxY(f) - side / 2);
    h.tileRadius = R;
    [h redrawArc];
    if (h.hidden) {
        h.hidden = NO;
        h.alpha = 0;
        h.transform = CGAffineTransformMakeScale(0.4, 0.4);
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.65 initialSpringVelocity:0.6
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{ h.alpha = 1; h.transform = CGAffineTransformIdentity; } completion:nil];
    }
    if (iv.subviews.lastObject != h) [iv bringSubviewToFront:h];
}

#pragma mark hook groups

%group HookSizes
%hook SBIconListGridLayout
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return CustomizeSizes(%orig); }
%end
%hook SBIconListGridLayoutConfiguration
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return CustomizeSizes(%orig); }
- (void)setIconGridSizeClassSizes:(SBHIconGridSizeClassSizes)s { %orig(CustomizeSizes(s)); }
%end
%hook SBIconListModel
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return CustomizeSizes(%orig); }
- (SBHIconGridSize)gridSizeForGridSizeClass:(NSUInteger)cls {
    SBHIconGridSize o = %orig;
    return CustomClass(cls) ? CustomizeSize(cls, o) : o;
}
- (id)initWithFolder:(id)f gridSize:(SBHIconGridSize)g gridSizeClassSizes:(SBHIconGridSizeClassSizes)s {
    return %orig(f, g, CustomizeSizes(s));
}
- (id)initWithUniqueIdentifier:(id)u folder:(id)f gridSize:(SBHIconGridSize)g gridSizeClassSizes:(SBHIconGridSizeClassSizes)s {
    return %orig(u, f, g, CustomizeSizes(s));
}
- (NSUInteger)allowedGridSizeClasses {
    NSUInteger m = %orig;
    id f = Call0(self, @"folder");
    if (gBaseBit && f && [NSStringFromClass([f class]) containsString:@"RootFolder"])
        m |= (gBaseBit << 1) | (gBaseBit << 2) | (gBaseBit << 3);
    return m;
}
%end
%hook SBFolder
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return CustomizeSizes(%orig); }
- (id)initWithUniqueIdentifier:(id)u displayName:(id)n maxListCount:(NSUInteger)m listGridSize:(SBHIconGridSize)g iconGridSizeClassSizes:(SBHIconGridSizeClassSizes)s {
    return %orig(u, n, m, g, CustomizeSizes(s));
}
- (id)initWithDisplayName:(id)n maxListCount:(NSUInteger)m listGridSize:(SBHIconGridSize)g iconGridSizeClassSizes:(SBHIconGridSizeClassSizes)s {
    return %orig(n, m, g, CustomizeSizes(s));
}
%end
%hook SBHIconManager
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return CustomizeSizes(%orig); }
- (SBHIconGridSizeClassSizes)gridSizeClassSizesForIconModel:(id)m { return CustomizeSizes(%orig); }
- (SBHIconGridSizeClassAreas)iconGridSizeClassAreas {
    SBHIconGridSizeClassAreas a = %orig;
    if (gResizeActive && a.areas[0] == 1) { a.areas[1] = 2; a.areas[2] = 2; a.areas[3] = 4; }
    return a;
}
%end
%hook SBIconListView
- (SBHIconGridSize)iconGridSizeForClass:(NSUInteger)cls {
    SBHIconGridSize o = %orig;
    return CustomClass(cls) ? CustomizeSize(cls, o) : o;
}
- (NSUInteger)iconGridSizeClassForIconGridSize:(SBHIconGridSize)g {
    if (gResizeActive) {
        if (g.columns == 1 && g.rows == 1) return 1;
        if (g.columns == 2 && g.rows == 1) return 2;
        if (g.columns == 1 && g.rows == 2) return 3;
        if (g.columns == 2 && g.rows == 2) return 4;
    }
    return %orig;
}
%end
%end

%group HookPin
%hook SBIconView
- (void)setCenter:(CGPoint)c {
    UIView *v = (UIView *)self;
    if (!gInPass && gOverlay) {
        objc_setAssociatedObject(v, kShadowCKey, [NSValue valueWithCGPoint:c], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        COISchedule(v.superview);
    }
    COIPin *p = COIPinFor(v);
    if (p && hypot(p.c.x - c.x, p.c.y - c.y) > 1) {
        static int n = 0;
        if (n++ < 60) COIDiag([NSString stringWithFormat:@"PIN override %@ native=%@ pinned=%@", IconKey([(SBIconView *)v icon]), COIPt(c), COIPt(p.c)]);
    }
    %orig(p ? p.c : c);
}
- (void)didMoveToSuperview {
    %orig;
    if (gOverlay && !gInPass) { COIEarly((UIView *)self); COISchedule(((UIView *)self).superview); }
}
- (void)didMoveToWindow {
    %orig;
    if (gOverlay && !gInPass) { COIEarly((UIView *)self); COISchedule(((UIView *)self).superview); }
}
- (void)setBounds:(CGRect)b {
    UIView *v = (UIView *)self;
    if (!gInPass && gOverlay)
        objc_setAssociatedObject(v, kShadowSKey, [NSValue valueWithCGSize:b.size], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    COIPin *p = COIPinFor(v);
    if (p) b = CGRectMake(b.origin.x, b.origin.y, p.s.width, p.s.height);
    %orig(b);
}
- (void)setFrame:(CGRect)f {
    UIView *v = (UIView *)self;
    if (!gInPass && gOverlay) {
        objc_setAssociatedObject(v, kShadowCKey, [NSValue valueWithCGPoint:CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f))], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(v, kShadowSKey, [NSValue valueWithCGSize:f.size], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        COISchedule(v.superview);
    }
    COIPin *p = COIPinFor(v);
    if (p) f = CGRectMake(p.c.x - p.s.width / 2, p.c.y - p.s.height / 2, p.s.width, p.s.height);
    %orig(f);
}
%end
%end

// Tell SpringBoard where the picture of a stretched icon really is (folder open animation, label, badge use it).
static BOOL COIStretchedRect(id selfObj, CGRect *out) {
    if (!gOverlay) return NO;
    UIView *v = selfObj;
    if (!objc_getAssociatedObject(v, kSpanKey)) return NO;
    NSValue *rv = objc_getAssociatedObject(v, kRectKey);
    if (!rv) return NO;
    *out = rv.CGRectValue;
    return YES;
}

// Folders open / close from a normal square icon: give the animation a square at the top-left of the tile.
static CGRect COIAnimRect(id selfObj, CGRect r) {
    id icon = [(SBIconView *)selfObj icon];
    if (![icon isKindOfClass:NSClassFromString(@"SBFolderIcon")]) return r;
    CGFloat s = MIN(r.size.width, r.size.height);
    static int n = 0;
    if (n++ < 40) {
        COIDiag([NSString stringWithFormat:@"FOLDER anim rect asked: tile=%@ -> square %.1f; callers: %@", COIRect(r), s,
                 [[[NSThread callStackSymbols] subarrayWithRange:NSMakeRange(1, MIN(4, [NSThread callStackSymbols].count - 1))] componentsJoinedByString:@" | "]]);
        COISnapshotSoon(@"folderopen", 0.6);
    }
    return CGRectMake(r.origin.x, r.origin.y, s, s);
}

%group HookFrames
%hook SBIconView
- (CGRect)iconImageFrame {
    CGRect r; if (COIStretchedRect(self, &r)) return COIAnimRect(self, r);
    return %orig;
}
- (CGRect)_frameForImageView {
    CGRect r; if (COIStretchedRect(self, &r)) return r;
    return %orig;
}
- (CGRect)_frameForVisibleImage {
    CGRect r; if (COIStretchedRect(self, &r)) return r;
    return %orig;
}
- (CGPoint)iconImageCenter {
    CGRect r; if (COIStretchedRect(self, &r)) { r = COIAnimRect(self, r); return CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)); }
    return %orig;
}
- (CGSize)iconImageVisibleSize {
    CGRect r; if (COIStretchedRect(self, &r)) return COIAnimRect(self, r).size;
    return %orig;
}
%end
%end

// ---- notification badges: always hidden, no switch ----
@interface SBIconBadgeView : UIView @end
static void COIKillBadge(UIView *b) {
    if (!b.hidden) b.hidden = YES;      // setHidden: below keeps it YES
    if (b.alpha != 0) b.alpha = 0;
    gBadgeKills++;
}
%group HookBadgeView
%hook SBIconBadgeView
- (void)didMoveToSuperview { %orig; COIKillBadge((UIView *)self); }
- (void)didMoveToWindow { %orig; COIKillBadge((UIView *)self); }
- (void)layoutSubviews { %orig; COIKillBadge((UIView *)self); }
- (void)setHidden:(BOOL)h { %orig(YES); }
- (void)setAlpha:(CGFloat)a { %orig(0); }
%end
%end
%group HookBadgeModel
%hook SBIcon
- (id)badgeNumberOrString { return nil; }
%end
%hook SBFolderIcon
- (id)badgeNumberOrString { return nil; }
%end
%end

%group HookOverlay
%hook SBIconListView
- (void)didMoveToWindow {
    %orig;
    static int n = 0;
    UIView *me = (UIView *)self;
    if (n++ < 120) COIDiag([NSString stringWithFormat:@"LIST didMoveToWindow %p window=%d frame=%@ hidden=%d", me, me.window != nil, COIRect(me.frame), me.hidden]);
}
- (void)layoutSubviews {
    %orig;
    COIPass((UIView *)self);
}
%end
%end

%group HookOverlayNow
%hook SBIconListView
- (void)layoutIconsNow {
    %orig;
    COIPass((UIView *)self);
}
%end
%end

%group HookSupport
%hook SBApplicationIcon
- (NSUInteger)supportedGridSizeClasses { return ExtendSupported(self, %orig); }
- (BOOL)isGridSizeClassAllowed:(NSUInteger)cls { BOOL r = %orig; return r || CustomClass(cls); }
%end
%hook SBFolderIcon
- (NSUInteger)supportedGridSizeClasses { return ExtendSupported(self, %orig); }
- (BOOL)isGridSizeClassAllowed:(NSUInteger)cls { BOOL r = %orig; return r || CustomClass(cls); }
%end
%end

// Android-style folder: 3 apps in a wide/tall folder, 9 in a big one.
%group HookFolderMini
%hook SBFolderIconImageView
- (CGSize)_interiorGridSize {
    STEP("interiorGridSize");
    CGSize o = %orig;
    CGSize b = ((UIView *)self).bounds.size;
    if (b.width < 1 || b.height < 1) return o;
    CGFloat ar = b.width / b.height;
    if (ar > 1.6) return CGSizeMake(3, 1);
    if (ar < 0.625) return CGSizeMake(1, 3);
    return o;
}
%end
%end

%group HookHandle
%hook SBIconView
- (void)layoutSubviews {
    %orig;
    STEP("IconView layoutSubviews");
    COIApplyView((UIView *)self);
    COIEnsure((UIView *)self);
    UpdateHandle((UIView *)self);
}
%end
%hook SBIconListView
- (void)setEditing:(BOOL)e animated:(BOOL)a {
    %orig;
    STEP("ListView setEditing");
    UIView *me = (UIView *)self;
    dispatch_async(dispatch_get_main_queue(), ^{ RefreshIconViews(me); });
}
%end
%end

#pragma mark - diagnostics

static void DumpDiagnostics(void) {
    NSMutableString *o = [NSMutableString string];
    [o appendFormat:@"ColorOSIcons 0.8.2 diagnostics\niOS %@, %@\n", [UIDevice currentDevice].systemVersion,
        [UIDevice currentDevice].model];
    [o appendFormat:@"prefs: enabled=%d recolor=%d style=%@ glyphScale=%.2f\n",
        gEnabled, gRestyleOthers, gStyle, gGlyphScale];
    [o appendFormat:@"hook installed: %d, hook calls so far: %d\n", gHookInstalled, gCalls];
    [o appendFormat:@"overlay=%d resizeEnabled=%d resizeActive=%d guardTripped=%d baseBit=%lu\n",
        gOverlay, gResizeEnabled, gResizeActive, gGuardTripped, (unsigned long)gBaseBit];
    @synchronized ([NSObject class]) {
        [o appendFormat:@"first calls:\n%@\n", [gCallLog componentsJoinedByString:@"\n"] ?: @"(none)"];
    }
    NSArray *names = @[@"SBIcon", @"SBLeafIcon", @"SBApplicationIcon", @"SBHIconImageCache", @"SBIconImageCache",
                       @"SBIconImageView", @"SBIconView", @"SBHIconManager"];
    for (NSString *n in names) {
        Class c = NSClassFromString(n);
        if (!c) { [o appendFormat:@"\n[%@] class NOT FOUND\n", n]; continue; }
        [o appendFormat:@"\n[%@] superclass=%@\n", n, class_getSuperclass(c)];
        for (Class k = c; k && k != [NSObject class]; k = class_getSuperclass(k)) {
            unsigned cnt = 0;
            Method *ms = class_copyMethodList(k, &cnt);
            for (unsigned i = 0; i < cnt; i++) {
                NSString *sel = NSStringFromSelector(method_getName(ms[i]));
                if ([sel rangeOfString:@"mage" options:NSCaseInsensitiveSearch].location != NSNotFound)
                    [o appendFormat:@"  %@  %@  %s\n", NSStringFromClass(k), sel, method_getTypeEncoding(ms[i])];
            }
            free(ms);
        }
    }
    [[NSFileManager defaultManager] createDirectoryAtPath:kDebugDir withIntermediateDirectories:YES
                                               attributes:nil error:nil];
    [o writeToFile:[kDebugDir stringByAppendingString:@"/debug.txt"] atomically:YES
          encoding:NSUTF8StringEncoding error:nil];
}

#pragma mark - crash log

static int gCrashFD = -1;
static char gCrashHeader[96];

static void COISignalHandler(int sig) {
    if (gCrashFD >= 0) {
        write(gCrashFD, gCrashHeader, strlen(gCrashHeader));
        { const char *st = gStep; write(gCrashFD, "last step: ", 11); if (st) write(gCrashFD, st, strlen(st)); write(gCrashFD, "\n", 1); }
        void *fr[64];
        int n = backtrace(fr, 64);
        backtrace_symbols_fd(fr, n, gCrashFD);
        fsync(gCrashFD);
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static NSUncaughtExceptionHandler *gPrevExc = NULL;
static void COIExceptionHandler(NSException *e) {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%s last step: %s\nexception %@: %@\n%@\n", gCrashHeader,
        gStep ?: "?", e.name, e.reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
    @synchronized ([NSObject class]) {
        [s appendFormat:@"calls: %@\n", [gCallLog componentsJoinedByString:@" | "] ?: @""];
    }
    if (gCrashFD >= 0) { write(gCrashFD, s.UTF8String, strlen(s.UTF8String)); fsync(gCrashFD); }
    if (gPrevExc) gPrevExc(e);
}

// Moves the previous run's crash log aside. YES if that crash went through this tweak.
static BOOL gCrashedAny = NO;
static BOOL COIRotateCrashLog(void) {
    NSString *cur = [kDebugDir stringByAppendingString:@"/crash.txt"];
    NSString *saved = [kDebugDir stringByAppendingString:@"/crash_saved.txt"];
    NSData *d = [NSData dataWithContentsOfFile:cur];
    if (d.length == 0) return NO;
    gCrashedAny = YES;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:saved error:nil];
    [fm moveItemAtPath:cur toPath:saved error:nil];
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    return s && [s rangeOfString:@"ColorOSIcons.dylib"].location != NSNotFound;
}

static void COIInstallCrashLog(void) {
    snprintf(gCrashHeader, sizeof(gCrashHeader), "=== crash resizeActive=%d v0.8.2 ===\n", gResizeActive ? 1 : 0);
    gCrashFD = open("/var/mobile/Library/ColorOSIcons/crash.txt", O_WRONLY | O_CREAT | O_APPEND | O_TRUNC, 0644);
    int sigs[] = { SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP };
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) signal(sigs[i], COISignalHandler);
    gPrevExc = NSGetUncaughtExceptionHandler();
    NSSetUncaughtExceptionHandler(&COIExceptionHandler);
}

#pragma mark - ctor

%ctor {
    NSLog(@"[ColorOSIcons] loaded");
    loadPrefs();

    // Crash guard: if the previous start did not reach a stable state, switch the risky features off.
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:kDebugDir withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL crashedUs = COIRotateCrashLog();
    BOOL tripped = [fm fileExistsAtPath:kDisabled];
    if (gResizeEnabled && !tripped && crashedUs) {
        [@"crash inside ColorOSIcons, see crash_saved.txt" writeToFile:kDisabled atomically:YES encoding:NSUTF8StringEncoding error:nil];
        tripped = YES;
    }
    if (gResizeEnabled && !tripped && gCrashedAny && [fm fileExistsAtPath:kMarker]) {
        [@"crash during previous start" writeToFile:kDisabled atomically:YES encoding:NSUTF8StringEncoding error:nil];
        tripped = YES;
    }
    gGuardTripped = tripped;
    gResizeActive = gResizeEnabled && !tripped;
    COIInstallCrashLog();
    if (gResizeActive) {
        [@"1" writeToFile:kMarker atomically:YES encoding:NSUTF8StringEncoding error:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [[NSFileManager defaultManager] removeItemAtPath:kMarker error:nil];
        });
    }
    // One-time backup of the home screen layout.
    NSString *bk = [kDebugDir stringByAppendingString:@"/IconState.backup.plist"];
    if (![fm fileExistsAtPath:bk])
        [fm copyItemAtPath:@"/var/mobile/Library/SpringBoard/IconState.plist" toPath:bk error:nil];

    Class ic = NSClassFromString(@"SBApplicationIcon");
    gHookInstalled = (ic != nil);
    if ([ic instancesRespondToSelector:@selector(generateIconImageWithInfo:)])   { %init(HookGenerate); }
    if ([ic instancesRespondToSelector:@selector(iconImageWithInfo:)])           { %init(HookIconImage); }
    if ([ic instancesRespondToSelector:@selector(unmaskedIconImageWithInfo:)])   { %init(HookUnmasked); }
    gOverlay = gResizeActive && [gResizeMode isEqualToString:@"overlay"];
    COIReloadSizes();
    if (gResizeActive && !gOverlay && NSClassFromString(@"SBIconListView")) { %init(HookInfo); }
    if (NSClassFromString(@"SBIconImageView")) { %init(HookImageView); }
    if (NSClassFromString(@"SBRootFolderController")) { %init(HookEditing); }
    if (gOverlay) {
        Class lvc = NSClassFromString(@"SBIconListView");
        if (lvc) {
            %init(HookOverlay);
            %init(HookPin);
            if ([lvc instancesRespondToSelector:@selector(layoutIconsNow)]) { %init(HookOverlayNow); }
        }
    } else if (gResizeActive) {
        if (NSClassFromString(@"SBIconListModel") && NSClassFromString(@"SBIconListView")) { %init(HookSizes); }
        %init(HookSupport);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ ReapplySizes(); });
    }
    if (gResizeActive) {
        if (!gOverlay && NSClassFromString(@"SBFolderIconImageView")) { %init(HookFolderMini); }
        if (NSClassFromString(@"SBIconView")) { %init(HookHandle); }
        if (gOverlay && NSClassFromString(@"SBIconView")) { %init(HookFrames); }
    }
    if (NSClassFromString(@"SBIconView") && NSClassFromString(@"SBHIconManager")) { %init(HookFolderLaunch); }
    // Notification badges (red circles) are removed for good: the view and the model value.
    if (NSClassFromString(@"SBIconBadgeView")) { %init(HookBadgeView); }
    {
        Class bi = NSClassFromString(@"SBIcon"), bf = NSClassFromString(@"SBFolderIcon");
        SEL bs = NSSelectorFromString(@"badgeNumberOrString");
        if (bi && bf && [bi instancesRespondToSelector:bs] && [bf instancesRespondToSelector:bs]) { %init(HookBadgeModel); }
    }
    NSLog(@"[ColorOSIcons] hook installed: %d", gHookInstalled);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ DumpDiagnostics(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ DumpDiagnostics(); });

    int t1, t2, t3, t4, t5;
    COIDiag([NSString stringWithFormat:@"START v0.8.2 overlay=%d resizeActive=%d guardTripped=%d iOS %@", gOverlay, gResizeActive, gGuardTripped,
             [UIDevice currentDevice].systemVersion]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ COISnapshot(@"start"); });
    // Settings -> "Collect report": snapshot of every page + one file with all logs.
    notify_register_dispatch("com.coloros.icons/report", &t3, dispatch_get_main_queue(), ^(int t) {
        COIDiag(@"REPORT requested");
        DumpDiagnostics();
        COISnapshot(@"manual");
        COIBuildReport();
    });
    // unlock / lock: the home screen layout broke right after unlocking, so record what happens then.
    notify_register_dispatch("com.apple.springboard.lockstate", &t4, dispatch_get_main_queue(), ^(int t) {
        uint64_t st = 0; notify_get_state(t, &st);
        COIDiag([NSString stringWithFormat:@"LOCKSTATE %llu", st]);
        if (st == 0) { COISnapshotSoon(@"unlock", 1.5); COISnapshotSoon(@"unlock_late", 6.0); }
    });
    notify_register_dispatch("com.apple.springboard.lockcomplete", &t5, dispatch_get_main_queue(), ^(int t) {
        COIDiag(@"LOCKCOMPLETE");
    });
    notify_register_dispatch("com.coloros.icons/reload", &t1, dispatch_get_main_queue(), ^(int t) {
        loadPrefs();
        COIReloadSizes();
    });
    // Settings -> "Apply (respring)". Icons are cached by SpringBoard, so a respring is needed.
    notify_register_dispatch("com.coloros.icons/respring", &t2, dispatch_get_main_queue(), ^(int t) {
        loadPrefs();
        RespringNow();
    });
}
