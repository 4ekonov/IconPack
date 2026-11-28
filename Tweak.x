// ColorOSIcons v0.1.2
// SpringBoard, iOS 15-17, rootless.
//
// 1) Bundled icon pack (light + dark) replaces stock icons by bundle ID.
//    Lookup order:  /var/mobile/Library/ColorOSIcons/Pack/<mode>/<bid>.png  (your own overrides)
//                   <jbroot>/Library/ColorOSIcons/Pack/<mode>/<bid>.png      (bundled)
// 2) Every app that has no icon in the pack (Telegram, VK, ...) is restyled:
//    dark mode  -> flat background removed, glyph placed on a dark tile
//    light mode -> flat background removed, glyph placed on a light tile
//
// Settings (Settings.app -> ColorOSIcons), domain com.coloros.icons:
//   style (auto|light|dark), enabled, usePack, restyleOthers, glyphScale
//
// NOTE: -[SBApplicationIcon generateIconImageWithInfo:] must exist on your iOS version.
// If icons do not change, send the log (see README).

#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>

typedef struct {
    CGSize size;
    CGFloat scale;
    CGFloat continuousCornerRadius;
} SBIconImageInfo;

@interface SBApplicationIcon : NSObject
- (NSString *)applicationBundleID;
- (NSString *)leafIdentifier;
@end

@interface SpringBoard : UIApplication
- (void)_relaunchSpringBoardNow;
@end

static NSString *const kDomain = @"com.coloros.icons";
static NSString *const kUserPack = @"/var/mobile/Library/ColorOSIcons/Pack";

static BOOL gEnabled = YES, gUsePack = YES, gRestyleOthers = YES;
static NSString *gStyle = @"auto";
static CGFloat gGlyphScale = 1.0;
static NSString *gBundledPack = nil;
static BOOL gHookInstalled = NO;
static int gCalls = 0;
static NSMutableArray<NSString *> *gCallLog = nil;
static NSString *const kDebugDir = @"/var/mobile/Library/ColorOSIcons";

static void Note(NSString *bid, NSString *what) {
    @synchronized ([NSObject class]) {
        if (!gCallLog) gCallLog = [NSMutableArray array];
        if (gCallLog.count < 40) [gCallLog addObject:[NSString stringWithFormat:@"%@ -> %@", bid, what]];
    }
}

static NSString *FirstExisting(NSArray<NSString *> *cands) {
    for (NSString *p in cands)
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
    return nil;
}

static void loadPrefs(void) {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kDomain];
    id v;
    gEnabled       = (v = [d objectForKey:@"enabled"])       ? [v boolValue] : YES;
    gUsePack       = (v = [d objectForKey:@"usePack"])       ? [v boolValue] : YES;
    gRestyleOthers = (v = [d objectForKey:@"restyleOthers"]) ? [v boolValue] : YES;
    gGlyphScale    = (v = [d objectForKey:@"glyphScale"])    ? [v doubleValue] : 1.0;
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

static CGPathRef CreateIconPath(CGSize size, CGFloat hintRadius) {
    CGFloat r = hintRadius > 0 ? hintRadius : size.width * 0.29;
    return CGPathCreateWithRoundedRect(CGRectMake(0, 0, size.width, size.height), r, r, NULL);
}

static UIGraphicsImageRenderer *Renderer(SBIconImageInfo info) {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = info.scale > 0 ? info.scale : [UIScreen mainScreen].scale;
    f.opaque = NO;
    return [[UIGraphicsImageRenderer alloc] initWithSize:info.size format:f];
}

// Icon from the pack, clipped to the icon shape. nil if the pack has no icon for this app.
static UIImage *PackIcon(NSString *bid, SBIconImageInfo info, BOOL dark) {
    NSString *mode = dark ? @"dark" : @"light";
    NSMutableArray *c = [NSMutableArray array];
    [c addObject:[NSString stringWithFormat:@"%@/%@/%@.png", kUserPack, mode, bid]];
    [c addObject:[NSString stringWithFormat:@"%@/%@.png", kUserPack, bid]];
    if (gBundledPack) [c addObject:[NSString stringWithFormat:@"%@/%@/%@.png", gBundledPack, mode, bid]];
    NSString *path = FirstExisting(c);
    if (!path) return nil;
    UIImage *src = [UIImage imageWithContentsOfFile:path];
    if (!src) return nil;

    return [Renderer(info) imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGPathRef p = CreateIconPath(info.size, info.continuousCornerRadius);
        CGContextAddPath(ctx.CGContext, p);
        CGContextClip(ctx.CGContext);
        CGPathRelease(p);
        [src drawInRect:CGRectMake(0, 0, info.size.width, info.size.height)];
    }];
}

typedef struct { uint8_t r, g, b, a; } Px;

static inline CGFloat Lum(CGFloat r, CGFloat g, CGFloat b) { return (0.299 * r + 0.587 * g + 0.114 * b) / 255.0; }
static inline CGFloat Sat(CGFloat r, CGFloat g, CGFloat b) {
    CGFloat mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
    return mx <= 0 ? 0 : (mx - mn) / mx;
}

// Restyle for apps that are not in the pack. Returns nil if the icon should stay as is.
static UIImage *Restyle(UIImage *orig, SBIconImageInfo info, BOOL dark) {
    if (!orig.CGImage) return nil;
    CGFloat scale = info.scale > 0 ? info.scale : 2.0;
    size_t W = (size_t)ceil(info.size.width * scale), H = (size_t)ceil(info.size.height * scale);
    if (W < 16 || H < 16) return nil;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef bc = CGBitmapContextCreate(NULL, W, H, 8, W * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!bc) return nil;
    CGContextDrawImage(bc, CGRectMake(0, 0, W, H), orig.CGImage);
    Px *px = (Px *)CGBitmapContextGetData(bc);
    if (!px) { CGContextRelease(bc); return nil; }

    // 1. Estimate the flat background from edge samples (skip transparent / masked-out pixels).
    size_t in = MAX((size_t)3, W / 40);
    size_t sxs[12] = { in, in, in, W - 1 - in, W - 1 - in, W - 1 - in, W / 4, W / 2, 3 * W / 4, W / 4, W / 2, 3 * W / 4 };
    size_t sys[12] = { H / 4, H / 2, 3 * H / 4, H / 4, H / 2, 3 * H / 4, in, in, in, H - 1 - in, H - 1 - in, H - 1 - in };
    Px smp[12]; int ns = 0;
    CGFloat ar = 0, ag = 0, ab = 0;
    for (int i = 0; i < 12; i++) {
        Px p = px[sys[i] * W + sxs[i]];
        if (p.a < 250) continue;
        smp[ns++] = p; ar += p.r; ag += p.g; ab += p.b;
    }
    if (ns < 6) { CGContextRelease(bc); return nil; }
    ar /= ns; ag /= ns; ab /= ns;
    CGFloat maxDev = 0;
    for (int i = 0; i < ns; i++) {
        CGFloat dr = smp[i].r - ar, dg = smp[i].g - ag, db = smp[i].b - ab;
        maxDev = MAX(maxDev, sqrt(dr * dr + dg * dg + db * db));
    }
    CGFloat bgLum = Lum(ar, ag, ab), bgSat = Sat(ar, ag, ab);

    // Photo / gradient / art -> keep. Icon already matches the target style -> keep.
    if (maxDev > 34) { CGContextRelease(bc); return nil; }
    if (dark && bgLum < 0.22) { CGContextRelease(bc); return nil; }
    if (!dark && bgLum > 0.88) { CGContextRelease(bc); return nil; }

    BOOL tintWhiteGlyph = (bgSat > 0.30 && bgLum < 0.88);

    // 2. Key out the background; recolor white glyphs on saturated backgrounds.
    for (size_t i = 0; i < W * H; i++) {
        Px p = px[i];
        if (p.a == 0) continue;
        CGFloat r = p.r, g = p.g, b = p.b;
        if (p.a < 255) { r = r * 255.0 / p.a; g = g * 255.0 / p.a; b = b * 255.0 / p.a; }
        CGFloat dr = r - ar, dg = g - ag, db = b - ab;
        CGFloat d = sqrt(dr * dr + dg * dg + db * db);
        CGFloat t = (d - 18.0) / (64.0 - 18.0);
        t = t < 0 ? 0 : (t > 1 ? 1 : t);
        CGFloat a = t * t * (3 - 2 * t) * (p.a / 255.0);
        if (tintWhiteGlyph && Lum(r, g, b) > 0.80 && Sat(r, g, b) < 0.22) { r = ar; g = ag; b = ab; }
        if (dark && Lum(r, g, b) < 0.25) { r = MIN(255, r + 120); g = MIN(255, g + 120); b = MIN(255, b + 120); }
        px[i].r = (uint8_t)(r * a); px[i].g = (uint8_t)(g * a); px[i].b = (uint8_t)(b * a); px[i].a = (uint8_t)(a * 255);
    }
    CGImageRef glyph = CGBitmapContextCreateImage(bc);
    CGContextRelease(bc);
    if (!glyph) return nil;

    // 3. Compose on a dark / light tile.
    UIImage *out = [Renderer(info) imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGPathRef p = CreateIconPath(info.size, info.continuousCornerRadius);
        CGContextSaveGState(c);
        CGContextAddPath(c, p);
        CGContextClip(c);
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
    @try {
        BOOL dark = IsDark();
        if (gUsePack) {
            UIImage *pk = PackIcon(bid, info, dark);
            if (pk) { Note(key, @"pack"); return pk; }
        }
        if (gRestyleOthers) {
            UIImage *rs = Restyle(orig, info, dark);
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

#pragma mark - diagnostics

static void DumpDiagnostics(void) {
    NSMutableString *o = [NSMutableString string];
    [o appendFormat:@"ColorOSIcons 0.1.2 diagnostics\niOS %@, %@\n", [UIDevice currentDevice].systemVersion,
        [UIDevice currentDevice].model];
    [o appendFormat:@"bundled pack dir: %@\n", gBundledPack ?: @"NOT FOUND"];
    NSString *probe = gBundledPack ? [gBundledPack stringByAppendingString:@"/light/com.apple.mobilephone.png"] : nil;
    [o appendFormat:@"probe png exists: %d\n", probe ? [[NSFileManager defaultManager] fileExistsAtPath:probe] : 0];
    [o appendFormat:@"prefs: enabled=%d usePack=%d restyleOthers=%d style=%@ glyphScale=%.2f\n",
        gEnabled, gUsePack, gRestyleOthers, gStyle, gGlyphScale];
    [o appendFormat:@"hook installed: %d, hook calls so far: %d\n", gHookInstalled, gCalls];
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

#pragma mark - ctor

%ctor {
    NSString *base = FirstExisting(@[@"/var/jb/Library/ColorOSIcons/Pack", @"/Library/ColorOSIcons/Pack",
                                      @"/var/jb/var/jb/Library/ColorOSIcons/Pack"]);
    gBundledPack = base;
    NSLog(@"[ColorOSIcons] loaded, bundled pack: %@", base ?: @"NOT FOUND");
    loadPrefs();

    Class ic = NSClassFromString(@"SBApplicationIcon");
    gHookInstalled = (ic != nil);
    if ([ic instancesRespondToSelector:@selector(generateIconImageWithInfo:)])   { %init(HookGenerate); }
    if ([ic instancesRespondToSelector:@selector(iconImageWithInfo:)])           { %init(HookIconImage); }
    if ([ic instancesRespondToSelector:@selector(unmaskedIconImageWithInfo:)])   { %init(HookUnmasked); }
    NSLog(@"[ColorOSIcons] hook installed: %d", gHookInstalled);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ DumpDiagnostics(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ DumpDiagnostics(); });

    int t1, t2;
    notify_register_dispatch("com.coloros.icons/reload", &t1, dispatch_get_main_queue(), ^(int t) {
        loadPrefs();
    });
    // Settings -> "Apply (respring)". Icons are cached by SpringBoard, so a respring is needed.
    notify_register_dispatch("com.coloros.icons/respring", &t2, dispatch_get_main_queue(), ^(int t) {
        loadPrefs();
        id app = [UIApplication sharedApplication];
        if ([app respondsToSelector:@selector(_relaunchSpringBoardNow)])
            [(SpringBoard *)app _relaunchSpringBoardNow];
        else
            exit(0);
    });
}
