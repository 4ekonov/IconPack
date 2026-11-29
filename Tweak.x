// ColorOSIcons v0.1.5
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
static CGFloat gIconScale = 1.0;
static BOOL gQuickPanel = YES;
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
    gIconScale     = (v = [d objectForKey:@"iconScale"])    ? [v doubleValue] : 1.0;
    if (gIconScale < 0.6 || gIconScale > 1.4) gIconScale = 1.0;
    gQuickPanel    = (v = [d objectForKey:@"quickPanel"])    ? [v boolValue] : YES;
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
    CGFloat a = size.width / 2, b = size.height / 2;
    for (int i = 0; i <= N; i++) {
        CGFloat t = 2 * M_PI * i / N;
        CGFloat c = cos(t), s = sin(t);
        CGFloat x = a + a * copysign(pow(fabs(c), 2.0 / n), c);
        CGFloat y = b + b * copysign(pow(fabs(s), 2.0 / n), s);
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

// Icon from the pack, clipped to the icon shape. nil if the pack has no icon for this app.
static UIImage *PackIcon(NSString *bid, SBIconImageInfo info, BOOL dark, BOOL clip) {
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
        CGContextSetInterpolationQuality(ctx.CGContext, kCGInterpolationHigh);
        if (clip) {
            CGPathRef p = CreateIconPath(info.size, info.continuousCornerRadius);
            CGContextAddPath(ctx.CGContext, p);
            CGContextClip(ctx.CGContext);
            CGPathRelease(p);
        }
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
        if (gUsePack) {
            UIImage *pk = PackIcon(bid, info, dark, clip);
            if (pk) { Note(key, @"pack"); return pk; }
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

// "Icon size": scales the icon artwork only (label and grid stay where they are).
%group HookImageView
%hook SBIconImageView
- (void)layoutSubviews {
    %orig;
    CGFloat sc = gEnabled ? gIconScale : 1.0;
    ((UIView *)self).layer.sublayerTransform =
        (fabs(sc - 1.0) < 0.01) ? CATransform3DIdentity : CATransform3DMakeScale(sc, sc, 1);
}
%end
%end

#pragma mark - quick panel (shown while the home screen is in edit mode)

static void RespringNow(void) {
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

static void HidePanel(void) {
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

    [c addSubview:PanelLabel(@"Тема и размер иконок", CGRectMake(18, 12, w - 36, 22), 16, UIFontWeightSemibold)];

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

    panel.alpha = 0;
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
    %orig;
    if (!gEnabled || !gQuickPanel) { HidePanel(); return; }
    UIViewController *vc = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (editing) ShowPanel(vc); else HidePanel();
    });
}
%end
%end

#pragma mark - diagnostics

static void DumpDiagnostics(void) {
    NSMutableString *o = [NSMutableString string];
    [o appendFormat:@"ColorOSIcons 0.1.5 diagnostics\niOS %@, %@\n", [UIDevice currentDevice].systemVersion,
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

static void DumpProbe(void) {
    NSArray *names = @[@"SBIcon", @"SBFolderIcon", @"SBWidgetIcon", @"SBHWidgetIcon", @"SBIconView",
        @"SBFolderIconView", @"SBFolderIconImageView", @"SBIconListView", @"SBIconListModel",
        @"SBIconListGridLayout", @"SBIconListGridLayoutConfiguration", @"SBHIconManager", @"SBIconController",
        @"SBHIconGridSizeClass", @"SBFolder", @"SBFolderSettings"];
    NSArray *keys = @[@"gridsize", @"sizeclass", @"supportedgrid", @"resiz", @"iconsize", @"miniicon",
        @"minicell", @"layoutforicon", @"spanning", @"iconlayout", @"gridcell", @"foldericonview", @"iconviewfor",
        @"launch", @"tapped", @"touchupinside", @"iconview:"];
    NSMutableString *o = [NSMutableString stringWithFormat:@"probe iOS %@\n", [UIDevice currentDevice].systemVersion];
    for (NSString *n in names) {
        Class c = NSClassFromString(n);
        if (!c) { [o appendFormat:@"\n[%@] NOT FOUND\n", n]; continue; }
        [o appendFormat:@"\n[%@] super=%@\n", n, class_getSuperclass(c)];
        for (Class k = c; k && k != [NSObject class] && k != [UIView class] && k != [UIResponder class]
                          && k != [UIViewController class]; k = class_getSuperclass(k)) {
            unsigned cnt = 0;
            Method *ms = class_copyMethodList(k, &cnt);
            for (unsigned i = 0; i < cnt; i++) {
                NSString *sel = NSStringFromSelector(method_getName(ms[i]));
                NSString *low = sel.lowercaseString;
                for (NSString *key in keys) {
                    if ([low containsString:key]) {
                        [o appendFormat:@" %@ %@ %s\n", NSStringFromClass(k), sel, method_getTypeEncoding(ms[i])];
                        break;
                    }
                }
            }
            free(ms);
        }
    }
    // Many small files (<3 KB each): long text gets cut when pasted into a chat.
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:kDebugDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableString *cur = [NSMutableString string];
    int idx = 1;
    for (NSString *ln in [o componentsSeparatedByString:@"\n"]) {
        if (cur.length && cur.length + ln.length + 1 > 3000) {
            [cur writeToFile:[NSString stringWithFormat:@"%@/probe_%d.txt", kDebugDir, idx++] atomically:YES
                    encoding:NSUTF8StringEncoding error:nil];
            cur = [NSMutableString string];
        }
        [cur appendFormat:@"%@\n", ln];
    }
    [cur writeToFile:[NSString stringWithFormat:@"%@/probe_%d.txt", kDebugDir, idx] atomically:YES
            encoding:NSUTF8StringEncoding error:nil];
    NSLog(@"[ColorOSIcons] probe written: %d files", idx);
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
    if (NSClassFromString(@"SBIconImageView")) { %init(HookImageView); }
    if (NSClassFromString(@"SBRootFolderController")) { %init(HookEditing); }
    NSLog(@"[ColorOSIcons] hook installed: %d", gHookInstalled);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ DumpDiagnostics(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ DumpProbe(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ DumpDiagnostics(); });

    int t1, t2;
    notify_register_dispatch("com.coloros.icons/reload", &t1, dispatch_get_main_queue(), ^(int t) {
        loadPrefs();
    });
    // Settings -> "Apply (respring)". Icons are cached by SpringBoard, so a respring is needed.
    notify_register_dispatch("com.coloros.icons/respring", &t2, dispatch_get_main_queue(), ^(int t) {
        loadPrefs();
        RespringNow();
    });
}
