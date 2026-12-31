// ColorOSIcons 0.9.0 - base: recolor, hidden badges, settings, diagnostics, crash guard. No resizing yet.
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <execinfo.h>
#import <signal.h>
#import <fcntl.h>
#import <unistd.h>
#import <dlfcn.h>

#define COI_VERSION "0.9.0"

typedef struct { CGSize size; CGFloat scale; CGFloat continuousCornerRadius; } SBIconImageInfo;

@interface SBApplicationIcon : NSObject @end
@interface SBIcon : NSObject @end
@interface SBFolderIcon : NSObject @end
@interface SBIconBadgeView : UIView @end
@interface SBIconImageView : UIView @end
@interface SBRootFolderController : UIViewController @end
@interface SBHIconManager : NSObject @end
@interface NSObject (COIPrivate)
- (void)_relaunchSpringBoardNow;
@end

static NSString *const kDir = @"/var/mobile/Library/ColorOSIcons";
static NSString *const kReportCopy = @"/var/mobile/Media/Downloads/ColorOSIcons-report.txt";

// ---------- state (declared first: -Werror, use-before-declare) ----------
static BOOL gEnabled = YES, gRestyle = YES, gGuardTripped = NO;
static NSString *gStyle = @"auto";
static CGFloat gGlyphScale = 1.0, gIconScale = 1.0;
static const char *volatile gStep = "start";
#define STEP(s) (gStep = (s))
static NSUInteger gBadgeKills = 0;
static NSUInteger gHookCalls[3] = {0, 0, 0};      // generate, iconImage, unmasked
static NSUInteger gRestyled = 0, gKept = 0, gErrors = 0;
static NSMutableDictionary<NSString *, NSString *> *gResults = nil;   // bundle id -> last verdict
static NSCache *gCache = nil;
static NSMutableArray<NSString *> *gDiag = nil;
static dispatch_queue_t gDiagQ = NULL;
static BOOL gDiagDirty = NO;
static int gCrashFD = -1;
static char gCrashHeader[96];
static NSUncaughtExceptionHandler *gPrevExc = NULL;
static struct sigaction gPrevAct[32];
static const void *kDoneKey = &kDoneKey;          // marks images we produced

static NSString *Path(NSString *name) { return [kDir stringByAppendingPathComponent:name]; }

static void WriteText(NSString *text, NSString *name) {
    [text writeToFile:Path(name) atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

#pragma mark - diagnostics log

static void DiagFlushLocked(void) {
    gDiagDirty = NO;
    WriteText([[gDiag componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"], @"diag.txt");
}

static void Diag(NSString *line) {
    if (!gDiagQ) return;
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"MM-dd HH:mm:ss.SSS";
    NSString *l = [NSString stringWithFormat:@"[%@] %@", [f stringFromDate:[NSDate date]], line];
    dispatch_async(gDiagQ, ^{
        [gDiag addObject:l];
        if (gDiag.count > 2500) [gDiag removeObjectsInRange:NSMakeRange(0, 500)];
        if (!gDiagDirty) {
            gDiagDirty = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), gDiagQ, ^{ DiagFlushLocked(); });
        }
    });
}

#pragma mark - prefs

static void LoadPrefs(void) {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:@"com.coloros.icons"];
    id v;
    gEnabled    = (v = [d objectForKey:@"enabled"])       ? [v boolValue] : YES;
    gRestyle    = (v = [d objectForKey:@"restyleOthers"]) ? [v boolValue] : YES;
    gGlyphScale = (v = [d objectForKey:@"glyphScale"])    ? [v doubleValue] : 1.0;
    gIconScale  = (v = [d objectForKey:@"iconScale"])     ? [v doubleValue] : 1.0;
    if (gGlyphScale < 0.5 || gGlyphScale > 1.4) gGlyphScale = 1.0;
    if (gIconScale < 0.6 || gIconScale > 1.4) gIconScale = 1.0;
    NSString *s = [d stringForKey:@"style"];
    gStyle = s.length ? [s copy] : @"auto";
}

static BOOL IsDark(void) {
    if ([gStyle isEqualToString:@"dark"]) return YES;
    if ([gStyle isEqualToString:@"light"]) return NO;
    return [UIScreen mainScreen].traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
}

#pragma mark - recolor

typedef struct { uint8_t r, g, b, a; } Px;

static inline CGFloat Lum(CGFloat r, CGFloat g, CGFloat b) { return (0.299 * r + 0.587 * g + 0.114 * b) / 255.0; }
static inline CGFloat Sat(CGFloat r, CGFloat g, CGFloat b) {
    CGFloat mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
    return mx <= 0 ? 0 : (mx - mn) / mx;
}
static inline CGFloat Dist(CGFloat r, CGFloat g, CGFloat b, CGFloat r2, CGFloat g2, CGFloat b2) {
    return sqrt((r - r2) * (r - r2) + (g - g2) * (g - g2) + (b - b2) * (b - b2));
}

// Superellipse n = 5 (the iOS icon shape).
static CGPathRef CreateIconPath(CGSize size) {
    CGMutablePathRef path = CGPathCreateMutable();
    CGFloat a = size.width / 2, b = size.height / 2;
    for (int i = 0; i <= 360; i++) {
        CGFloat t = 2 * M_PI * i / 360, c = cos(t), s = sin(t);
        CGFloat x = a + a * copysign(pow(fabs(c), 0.4), c);
        CGFloat y = b + b * copysign(pow(fabs(s), 0.4), s);
        if (i == 0) CGPathMoveToPoint(path, NULL, x, y); else CGPathAddLineToPoint(path, NULL, x, y);
    }
    CGPathCloseSubpath(path);
    return path;
}

// Returns nil when the icon must stay as it is; `why` gets the reason.
static UIImage *Restyle(UIImage *orig, SBIconImageInfo info, BOOL dark, BOOL clip, NSString **why) {
    CGFloat sc = MAX(info.scale, [UIScreen mainScreen].scale);
    size_t outW = (size_t)ceil(info.size.width * sc), outH = (size_t)ceil(info.size.height * sc);
    if (outW < 16 || outH < 16 || outW > 1024 || outH > 1024) { *why = @"size out of range"; return nil; }
    size_t W = outW * 2, H = outH * 2;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef bc = CGBitmapContextCreate(NULL, W, H, 8, W * 4, cs,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!bc) { *why = @"no context"; return nil; }
    CGContextSetInterpolationQuality(bc, kCGInterpolationHigh);
    CGContextDrawImage(bc, CGRectMake(0, 0, W, H), orig.CGImage);
    Px *px = (Px *)CGBitmapContextGetData(bc);
    if (!px) { CGContextRelease(bc); *why = @"no pixels"; return nil; }

    // 1. background = vertical gradient between the averaged top and bottom edge samples
    size_t in = MAX((size_t)4, W / 40);
    size_t xs[3] = { W / 4, W / 2, 3 * W / 4 }, ys[3] = { H / 4, H / 2, 3 * H / 4 };
    Px tp[3], bp[3]; int nt = 0, nb = 0;
    for (int i = 0; i < 3; i++) {
        Px p = px[in * W + xs[i]];            if (p.a >= 250) tp[nt++] = p;
        Px q = px[(H - 1 - in) * W + xs[i]];  if (q.a >= 250) bp[nb++] = q;
    }
    if (nt < 2 || nb < 2) { CGContextRelease(bc); *why = @"transparent edges"; return nil; }
    CGFloat tr = 0, tg = 0, tb = 0, br = 0, bg = 0, bb = 0;
    for (int i = 0; i < nt; i++) { tr += tp[i].r; tg += tp[i].g; tb += tp[i].b; }
    for (int i = 0; i < nb; i++) { br += bp[i].r; bg += bp[i].g; bb += bp[i].b; }
    tr /= nt; tg /= nt; tb /= nt; br /= nb; bg /= nb; bb /= nb;

    // 2. spread of the control points around the model
    CGFloat maxDev = 0;
    for (int i = 0; i < nt; i++) maxDev = MAX(maxDev, Dist(tp[i].r, tp[i].g, tp[i].b, tr, tg, tb));
    for (int i = 0; i < nb; i++) maxDev = MAX(maxDev, Dist(bp[i].r, bp[i].g, bp[i].b, br, bg, bb));
    for (int i = 0; i < 3; i++) {
        CGFloat t = (CGFloat)ys[i] / (H - 1);
        CGFloat er = tr + (br - tr) * t, eg = tg + (bg - tg) * t, eb = tb + (bb - tb) * t;
        size_t side[2] = { in, W - 1 - in };
        for (int k = 0; k < 2; k++) {
            Px p = px[ys[i] * W + side[k]];
            if (p.a >= 250) maxDev = MAX(maxDev, Dist(p.r, p.g, p.b, er, eg, eb));
        }
    }
    CGFloat ar = (tr + br) / 2, ag = (tg + bg) / 2, ab = (tb + bb) / 2;
    CGFloat bgLum = Lum(ar, ag, ab), bgSat = Sat(ar, ag, ab);
    if (maxDev > 34)          { CGContextRelease(bc); *why = [NSString stringWithFormat:@"complex art (dev %.0f)", maxDev]; return nil; }
    if (dark && bgLum < 0.22) { CGContextRelease(bc); *why = @"already dark"; return nil; }
    if (!dark && bgLum > 0.88){ CGContextRelease(bc); *why = @"already light"; return nil; }

    BOOL tintWhite = (bgSat > 0.30 && bgLum < 0.88) || (!dark && bgLum < 0.5);

    // 3. key out the background, recolor the glyph
    for (size_t y = 0; y < H; y++) {
        CGFloat t = (CGFloat)y / (H - 1);
        CGFloat er = tr + (br - tr) * t, eg = tg + (bg - tg) * t, eb = tb + (bb - tb) * t;
        for (size_t x = 0; x < W; x++) {
            size_t i = y * W + x;
            Px p = px[i];
            if (p.a == 0) continue;
            CGFloat r = p.r, g = p.g, b = p.b;
            if (p.a < 255) { r = MIN(255, r * 255.0 / p.a); g = MIN(255, g * 255.0 / p.a); b = MIN(255, b * 255.0 / p.a); }
            CGFloat k = (Dist(r, g, b, er, eg, eb) - 18.0) / (64.0 - 18.0);
            k = k < 0 ? 0 : (k > 1 ? 1 : k);
            CGFloat a = k * k * (3 - 2 * k) * (p.a / 255.0);
            if (tintWhite && Lum(r, g, b) > 0.80 && Sat(r, g, b) < 0.22) { r = ar; g = ag; b = ab; }
            if (dark && Lum(r, g, b) < 0.25) { r = MIN(255, r + 120); g = MIN(255, g + 120); b = MIN(255, b + 120); }
            px[i].r = (uint8_t)(r * a); px[i].g = (uint8_t)(g * a); px[i].b = (uint8_t)(b * a); px[i].a = (uint8_t)(a * 255);
        }
    }
    CGImageRef glyph = CGBitmapContextCreateImage(bc);
    CGContextRelease(bc);
    if (!glyph) { *why = @"no glyph"; return nil; }

    // 4. compose on the tile
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = sc;
    f.opaque = NO;
    UIGraphicsImageRenderer *rd = [[UIGraphicsImageRenderer alloc] initWithSize:info.size format:f];
    CGFloat gs = gGlyphScale;
    UIImage *out = [rd imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        if (clip) {
            CGPathRef p = CreateIconPath(info.size);
            CGContextAddPath(c, p);
            CGContextClip(c);
            CGPathRelease(p);
        }
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        CGFloat dk[8] = { 0.204, 0.208, 0.231, 1,   0.090, 0.090, 0.106, 1 };
        CGFloat lt[8] = { 1.000, 1.000, 1.000, 1,   0.925, 0.933, 0.949, 1 };
        CGFloat locs[2] = { 0, 1 };
        CGGradientRef gr = CGGradientCreateWithColorComponents(rgb, dark ? dk : lt, locs, 2);
        CGContextDrawLinearGradient(c, gr, CGPointZero, CGPointMake(0, info.size.height), 0);
        CGGradientRelease(gr);
        CGColorSpaceRelease(rgb);
        CGFloat w = info.size.width * gs, h = info.size.height * gs;
        CGContextTranslateCTM(c, 0, info.size.height);
        CGContextScaleCTM(c, 1, -1);
        CGContextDrawImage(c, CGRectMake((info.size.width - w) / 2, (info.size.height - h) / 2, w, h), glyph);
    }];
    CGImageRelease(glyph);
    *why = @"restyled";
    return out;
}

// Cheap fingerprint of the source picture, so a changed app icon is not served from our cache.
static uint32_t Fingerprint(CGImageRef img) {
    uint8_t buf[8 * 8 * 4] = {0};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(buf, 8, 8, 8, 32, cs, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return 0;
    CGContextDrawImage(c, CGRectMake(0, 0, 8, 8), img);
    CGContextRelease(c);
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < sizeof(buf); i++) h = (h ^ buf[i]) * 16777619u;
    return h;
}

static NSString *StringFrom(id obj, NSString *selName) {
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return nil;
    id (*f)(id, SEL) = (id (*)(id, SEL))[obj methodForSelector:s];
    id v = f(obj, s);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static UIImage *Process(id icon, UIImage *orig, SBIconImageInfo info, int hook) {
    @synchronized (gResults) { gHookCalls[hook]++; }
    if (!gEnabled || !gRestyle || !orig.CGImage || info.size.width < 8 || info.size.height < 8) return orig;
    if (objc_getAssociatedObject(orig, kDoneKey)) return orig;
    STEP("restyle");
    @try {
        NSString *bid = StringFrom(icon, @"applicationBundleID") ?: StringFrom(icon, @"leafIdentifier");
        if (!bid.length || [bid isEqualToString:@"com.apple.mobilecal"]) return orig;   // calendar keeps its live date
        BOOL dark = IsDark(), clip = (hook != 2);
        NSString *key = [NSString stringWithFormat:@"%@|%.1fx%.1f@%.0f|%d%d|%.2f|%08x", bid, info.size.width,
                         info.size.height, info.scale, dark, clip, gGlyphScale, Fingerprint(orig.CGImage)];
        id hit = [gCache objectForKey:key];
        if (hit) return [hit isKindOfClass:[UIImage class]] ? hit : orig;
        NSString *why = @"";
        UIImage *out = Restyle(orig, info, dark, clip, &why);
        if (out) objc_setAssociatedObject(out, kDoneKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [gCache setObject:(out ?: (id)[NSNull null]) forKey:key];
        @synchronized (gResults) {
            if (out) gRestyled++; else gKept++;
            gResults[bid] = [NSString stringWithFormat:@"%@ %.0fx%.0f hook%d", why, info.size.width, info.size.height, hook];
        }
        return out ?: orig;
    } @catch (NSException *e) {
        @synchronized (gResults) { gErrors++; }
        Diag([NSString stringWithFormat:@"ERROR restyle %@: %@", e.name, e.reason]);
        return orig;
    }
}

%group Generate
%hook SBApplicationIcon
- (UIImage *)generateIconImageWithInfo:(SBIconImageInfo)info { return Process(self, %orig, info, 0); }
%end
%end

%group IconImage
%hook SBApplicationIcon
- (UIImage *)iconImageWithInfo:(SBIconImageInfo)info { return Process(self, %orig, info, 1); }
%end
%end

%group Unmasked
%hook SBApplicationIcon
- (UIImage *)unmaskedIconImageWithInfo:(SBIconImageInfo)info { return Process(self, %orig, info, 2); }
%end
%end

#pragma mark - icon size (1x1 only; touched only when the slider is not 1.0)

%group IconScale
%hook SBIconImageView
- (void)layoutSubviews {
    %orig;
    STEP("iconScale");
    UIView *v = (UIView *)self;
    CGSize s = v.bounds.size;
    if (s.width > 20 && s.width <= 100 && fabs(s.width - s.height) < 2)
        v.transform = CGAffineTransformMakeScale(gIconScale, gIconScale);
}
%end
%end

#pragma mark - notification badges: always hidden

static void KillBadge(UIView *b) {
    if (!b.hidden) b.hidden = YES;
    if (b.alpha != 0) b.alpha = 0;
    gBadgeKills++;
}

%group BadgeView
%hook SBIconBadgeView
- (void)didMoveToSuperview { %orig; KillBadge((UIView *)self); }
- (void)didMoveToWindow { %orig; KillBadge((UIView *)self); }
- (void)layoutSubviews { %orig; KillBadge((UIView *)self); }
- (void)setHidden:(BOOL)h { %orig(YES); }
- (void)setAlpha:(CGFloat)a { %orig(0); }
%end
%end

%group BadgeIcon
%hook SBIcon
- (id)badgeNumberOrString { return nil; }
%end
%end

%group BadgeApp
%hook SBApplicationIcon
- (id)badgeNumberOrString { return nil; }
%end
%end

%group BadgeFolder
%hook SBFolderIcon
- (id)badgeNumberOrString { return nil; }
%end
%end

#pragma mark - snapshots and probe (read-only)

// Calls a zero-argument getter and prints whatever type it really returns (types differ between iOS versions).
static NSString *Get(id obj, NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return @"-";
    @try {
        NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments != 2) return @"?";
        const char *t = sig.methodReturnType;
        while (*t && strchr("rnNoORV", *t)) t++;
        if (*t == 'v') return @"void";
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.selector = sel;
        [inv invokeWithTarget:obj];
        NSUInteger len = sig.methodReturnLength;
        if (*t == '@') {
            __unsafe_unretained id o = nil;
            [inv getReturnValue:&o];
            NSString *d = o ? [o description] : @"nil";
            return d.length > 300 ? [d substringToIndex:300] : d;
        }
        uint8_t raw[256] = {0};
        if (len > sizeof(raw)) return @"too big";
        [inv getReturnValue:raw];
        if (strchr("cCsSiIlLqQB", *t)) {
            unsigned long long v = 0;
            memcpy(&v, raw, MIN(len, sizeof(v)));
            return [NSString stringWithFormat:@"%llu", v];
        }
        if (strstr(t, "{CGRect=")) { CGRect r; memcpy(&r, raw, sizeof(r)); return NSStringFromCGRect(r); }
        if (strstr(t, "{CGSize=") == t) { CGSize z; memcpy(&z, raw, sizeof(z)); return NSStringFromCGSize(z); }
        if (strstr(t, "{CGPoint=") == t) { CGPoint p; memcpy(&p, raw, sizeof(p)); return NSStringFromCGPoint(p); }
        NSMutableString *s = [NSMutableString stringWithFormat:@"%s u16:", t];
        for (NSUInteger i = 0; i + 1 < len; i += 2) [s appendFormat:@" %u", raw[i] | (raw[i + 1] << 8)];
        return s;
    } @catch (NSException *e) {
        return [@"exception " stringByAppendingString:e.name];
    }
}

static id Obj(id o, NSString *selName) {
    SEL s = NSSelectorFromString(selName);
    if (![o respondsToSelector:s]) return nil;
    NSMethodSignature *sig = [o methodSignatureForSelector:s];
    if (!sig || sig.methodReturnType[0] != '@') return nil;
    id (*f)(id, SEL) = (id (*)(id, SEL))[o methodForSelector:s];
    return f(o, s);
}

static void Walk(UIView *v, Class cls, NSMutableArray *found) {
    if ([v isKindOfClass:cls]) [found addObject:v];
    for (UIView *s in v.subviews) Walk(s, cls, found);
}

static void Snapshot(NSString *reason) {
    STEP("snapshot");
    Class lvc = NSClassFromString(@"SBIconListView"), ivc = NSClassFromString(@"SBIconView");
    Class bvc = NSClassFromString(@"SBIconBadgeView");
    NSMutableString *o = [NSMutableString stringWithFormat:@"snapshot %@ %@\n", reason, [NSDate date]];
    @try {
        NSMutableArray *lists = [NSMutableArray array];
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)sc).windows) if (lvc) Walk(w, lvc, lists);
        }
        [o appendFormat:@"lists: %lu\n", (unsigned long)lists.count];
        for (UIView *lv in lists) {
            id model = Obj(lv, @"model");
            [o appendFormat:@"\n== %@ %p frame=%@ hidden=%d location=%@\n", NSStringFromClass([lv class]), lv,
                NSStringFromCGRect(lv.frame), lv.hidden, Get(lv, @"iconLocation")];
            [o appendFormat:@"   model=%@ gridSize=%@ sizes=%@ allowed=%@\n", NSStringFromClass([model class]),
                Get(model, @"gridSize"), Get(model, @"iconGridSizeClassSizes"), Get(model, @"allowedGridSizeClasses")];
            NSMutableArray *views = [NSMutableArray array];
            if (ivc) Walk(lv, ivc, views);
            for (UIView *iv in views) {
                id icon = Obj(iv, @"icon");
                NSMutableArray *badges = [NSMutableArray array];
                if (bvc) Walk(iv, bvc, badges);
                UIView *b = badges.firstObject;
                NSString *key = StringFrom(icon, @"applicationBundleID") ?: StringFrom(icon, @"displayName");
                [o appendFormat:@" %@ [%@] class=%@ supported=%@ center=%@ bounds=%@ image=%@ alpha=%.2f hidden=%d badge=%@\n",
                    key, NSStringFromClass([icon class]), Get(icon, @"gridSizeClass"), Get(icon, @"supportedGridSizeClasses"),
                    NSStringFromCGPoint(iv.center), NSStringFromCGSize(iv.bounds.size), Get(iv, @"iconImageFrame"),
                    iv.alpha, iv.hidden, b ? (b.hidden ? @"hidden" : @"VISIBLE") : @"none"];
            }
        }
    } @catch (NSException *e) {
        [o appendFormat:@"snapshot exception %@: %@\n", e.name, e.reason];
    }
    WriteText(o, [NSString stringWithFormat:@"snapshot_%@.txt", reason]);
}

static void SnapshotLater(NSString *reason, double delay) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        Snapshot(reason);
    });
}

// Facts needed for the resize stage: class layout, method type encodings, grid size symbols.
static void Probe(void) {
    STEP("probe");
    NSMutableString *o = [NSMutableString stringWithFormat:@"probe %s, iOS %@\n", COI_VERSION, [UIDevice currentDevice].systemVersion];
    NSArray *classes = @[@"SBIcon", @"SBLeafIcon", @"SBApplicationIcon", @"SBFolderIcon", @"SBWidgetIcon", @"SBFolder",
                         @"SBRootFolder", @"SBIconListModel", @"SBIconListView", @"SBIconView", @"SBIconImageView",
                         @"SBFolderIconImageView", @"SBIconBadgeView", @"SBHIconManager", @"SBHIconModel",
                         @"SBIconListGridLayoutConfiguration", @"SBRootFolderController"];
    NSArray *words = @[@"grid", @"sizeclass", @"image", @"badge", @"mini", @"widget"];
    for (NSString *n in classes) {
        Class c = NSClassFromString(n);
        if (!c) { [o appendFormat:@"\n[%@] NOT FOUND\n", n]; continue; }
        [o appendFormat:@"\n[%@] : %@\n", n, NSStringFromClass(class_getSuperclass(c))];
        unsigned cnt = 0;
        Method *ms = class_copyMethodList(c, &cnt);
        for (unsigned i = 0; i < cnt; i++) {
            NSString *sel = NSStringFromSelector(method_getName(ms[i]));
            for (NSString *w in words) {
                if ([sel rangeOfString:w options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
                [o appendFormat:@"  %@  %s\n", sel, method_getTypeEncoding(ms[i])];
                break;
            }
        }
        free(ms);
        if ([n isEqualToString:@"SBIconView"] || [n isEqualToString:@"SBFolderIconImageView"]) {
            Ivar *iv = class_copyIvarList(c, &cnt);
            for (unsigned i = 0; i < cnt; i++)
                [o appendFormat:@"  ivar %s %s\n", ivar_getName(iv[i]), ivar_getTypeEncoding(iv[i]) ?: "?"];
            free(iv);
        }
    }
    [o appendString:@"\nsymbols:\n"];
    for (NSString *base in @[@"SBHIconGridSizeClass", @"SBIconGridSizeClass"]) {
        for (NSString *suf in @[@"Default", @"Small", @"Medium", @"Large", @"ExtraLarge", @"NewsLargeTall", @"Invalid", @"Sizes"]) {
            NSString *name = [base stringByAppendingString:suf];
            if (dlsym(RTLD_DEFAULT, name.UTF8String)) [o appendFormat:@"  %@ exists\n", name];
        }
    }
    WriteText(o, @"debug.txt");
}

static void BuildReport(void) {
    dispatch_sync(gDiagQ, ^{ DiagFlushLocked(); });
    NSMutableString *o = [NSMutableString stringWithFormat:@"##### ColorOSIcons report %s #####\n%@\niOS %@\n",
        COI_VERSION, [NSDate date], [UIDevice currentDevice].systemVersion];
    [o appendFormat:@"enabled=%d recolor=%d style=%@ dark=%d glyph=%.2f iconScale=%.2f guardTripped=%d\n",
        gEnabled, gRestyle, gStyle, IsDark(), gGlyphScale, gIconScale, gGuardTripped];
    @synchronized (gResults) {
        [o appendFormat:@"hook calls: generate=%lu iconImage=%lu unmasked=%lu\nrestyled=%lu kept=%lu errors=%lu badgesHidden=%lu\n",
            (unsigned long)gHookCalls[0], (unsigned long)gHookCalls[1], (unsigned long)gHookCalls[2],
            (unsigned long)gRestyled, (unsigned long)gKept, (unsigned long)gErrors, (unsigned long)gBadgeKills];
        [o appendString:@"\n----- icons -----\n"];
        for (NSString *k in [gResults.allKeys sortedArrayUsingSelector:@selector(compare:)])
            [o appendFormat:@"%@: %@\n", k, gResults[k]];
    }
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:kDir error:nil];
    for (NSString *f in [files sortedArrayUsingSelector:@selector(compare:)]) {
        if (![f hasSuffix:@".txt"] || [f isEqualToString:@"report.txt"]) continue;
        NSString *s = [NSString stringWithContentsOfFile:Path(f) encoding:NSUTF8StringEncoding error:nil];
        [o appendFormat:@"\n----- %@ -----\n%@\n", f, s ?: @"(unreadable)"];
    }
    WriteText(o, @"report.txt");
    NSError *err = nil;
    if (![o writeToFile:kReportCopy atomically:YES encoding:NSUTF8StringEncoding error:&err])
        Diag([NSString stringWithFormat:@"ERROR report copy: %@", err.localizedDescription]);
}

#pragma mark - event hooks (logging only)

%group Editing
%hook SBRootFolderController
- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
    %orig;
    STEP("setEditing");
    Diag([NSString stringWithFormat:@"EDITING %d", editing]);
}
%end
%end

%group Taps
%hook SBHIconManager
- (void)iconTapped:(id)iconView {
    STEP("iconTapped");
    id icon = Obj(iconView, @"icon");
    if ([icon isKindOfClass:NSClassFromString(@"SBFolderIcon")]) {
        Diag(@"FOLDER open");
        SnapshotLater(@"folderopen", 1.0);
    }
    %orig;
}
%end
%end

#pragma mark - crash guard

// Frames 0 and 1 are this handler and the signal trampoline. Writing them would blame
// every SpringBoard crash on us, so they are skipped.
static void SignalHandler(int sig) {
    if (gCrashFD >= 0) {
        const char *st = gStep;
        write(gCrashFD, gCrashHeader, strlen(gCrashHeader));
        write(gCrashFD, "last step: ", 11);
        write(gCrashFD, st, strlen(st));
        write(gCrashFD, "\n", 1);
        void *fr[64];
        int n = backtrace(fr, 64);
        if (n > 2) backtrace_symbols_fd(fr + 2, n - 2, gCrashFD);
        fsync(gCrashFD);
    }
    if (sig > 0 && sig < 32) sigaction(sig, &gPrevAct[sig], NULL);
    raise(sig);
}

static void ExceptionHandler(NSException *e) {
    NSString *s = [NSString stringWithFormat:@"%slast step: %s\nexception %@: %@\n%@\n", gCrashHeader, gStep,
        e.name, e.reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
    if (gCrashFD >= 0) { write(gCrashFD, s.UTF8String, strlen(s.UTF8String)); fsync(gCrashFD); }
    if (gPrevExc) gPrevExc(e);
}

static void StartGuard(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *d = [NSData dataWithContentsOfFile:Path(@"crash.txt")];
    BOOL crashed = d.length > 0, ours = NO;
    if (crashed) {
        NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        ours = [s containsString:@"ColorOSIcons.dylib"];
        [fm removeItemAtPath:Path(@"crash_saved.txt") error:nil];
        [fm moveItemAtPath:Path(@"crash.txt") toPath:Path(@"crash_saved.txt") error:nil];
    }
    gGuardTripped = [fm fileExistsAtPath:Path(@".disabled")];
    if (!gGuardTripped && (ours || (crashed && [fm fileExistsAtPath:Path(@".starting")]))) {
        WriteText(ours ? @"crash inside ColorOSIcons" : @"crash during previous start", @".disabled");
        gGuardTripped = YES;
    }
    WriteText(@"1", @".starting");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [[NSFileManager defaultManager] removeItemAtPath:Path(@".starting") error:nil];
    });
    snprintf(gCrashHeader, sizeof(gCrashHeader), "=== crash v" COI_VERSION " ===\n");
    gCrashFD = open(Path(@"crash.txt").fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    int sigs[] = { SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP };
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = SignalHandler;
    sigemptyset(&sa.sa_mask);
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) sigaction(sigs[i], &sa, &gPrevAct[sigs[i]]);
    gPrevExc = NSGetUncaughtExceptionHandler();
    NSSetUncaughtExceptionHandler(&ExceptionHandler);
}

#pragma mark - init

static void Respring(void) {
    Diag(@"RESPRING");
    dispatch_sync(gDiagQ, ^{ DiagFlushLocked(); });
    [[NSFileManager defaultManager] removeItemAtPath:Path(@".starting") error:nil];
    UIApplication *app = [UIApplication sharedApplication];
    if ([app respondsToSelector:@selector(_relaunchSpringBoardNow)]) [(NSObject *)app _relaunchSpringBoardNow];
    else exit(0);
}

static BOOL Has(Class c, NSString *sel) { return c && [c instancesRespondToSelector:NSSelectorFromString(sel)]; }

%ctor {
    @autoreleasepool {
        [[NSFileManager defaultManager] createDirectoryAtPath:kDir withIntermediateDirectories:YES attributes:nil error:nil];
        gDiag = [NSMutableArray array];
        gDiagQ = dispatch_queue_create("com.coloros.icons.diag", DISPATCH_QUEUE_SERIAL);
        gResults = [NSMutableDictionary dictionary];
        gCache = [NSCache new];
        gCache.countLimit = 600;
        LoadPrefs();
        StartGuard();
        Diag([NSString stringWithFormat:@"START " COI_VERSION " enabled=%d style=%@ guardTripped=%d iOS %@",
              gEnabled, gStyle, gGuardTripped, [UIDevice currentDevice].systemVersion]);

        // Settings buttons work even when the tweak is switched off.
        int token;
        notify_register_dispatch("com.coloros.icons/reload", &token, dispatch_get_main_queue(), ^(int t) { LoadPrefs(); });
        notify_register_dispatch("com.coloros.icons/respring", &token, dispatch_get_main_queue(), ^(int t) { Respring(); });
        notify_register_dispatch("com.coloros.icons/report", &token, dispatch_get_main_queue(), ^(int t) {
            Diag(@"REPORT requested");
            Probe();
            Snapshot(@"manual");
            BuildReport();
        });
        notify_register_dispatch("com.apple.springboard.lockstate", &token, dispatch_get_main_queue(), ^(int t) {
            uint64_t st = 0;
            notify_get_state(t, &st);
            Diag([NSString stringWithFormat:@"LOCKSTATE %llu", st]);
            if (st == 0) { SnapshotLater(@"unlock", 1.5); SnapshotLater(@"unlock_late", 6.0); }
        });
        notify_register_dispatch("com.apple.springboard.lockcomplete", &token, dispatch_get_main_queue(), ^(int t) {
            Diag(@"LOCKCOMPLETE");
        });
        SnapshotLater(@"start", 12.0);

        if (!gEnabled) return;

        Class app = NSClassFromString(@"SBApplicationIcon");
        Class icon = NSClassFromString(@"SBIcon"), folder = NSClassFromString(@"SBFolderIcon");
        BOOL g = Has(app, @"generateIconImageWithInfo:"), i = Has(app, @"iconImageWithInfo:"),
             u = Has(app, @"unmaskedIconImageWithInfo:");
        if (g) { %init(Generate); }
        if (i) { %init(IconImage); }
        if (u) { %init(Unmasked); }
        if (NSClassFromString(@"SBIconBadgeView")) { %init(BadgeView); }
        if (Has(icon, @"badgeNumberOrString")) { %init(BadgeIcon); }
        if (Has(app, @"badgeNumberOrString")) { %init(BadgeApp); }
        if (Has(folder, @"badgeNumberOrString")) { %init(BadgeFolder); }
        if (fabs(gIconScale - 1.0) >= 0.01 && NSClassFromString(@"SBIconImageView")) { %init(IconScale); }
        if (Has(NSClassFromString(@"SBRootFolderController"), @"setEditing:animated:")) { %init(Editing); }
        if (Has(NSClassFromString(@"SBHIconManager"), @"iconTapped:")) { %init(Taps); }
        Diag([NSString stringWithFormat:@"HOOKS generate=%d iconImage=%d unmasked=%d", g, i, u]);
    }
}
