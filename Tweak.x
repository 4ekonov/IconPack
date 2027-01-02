// ColorOSIcons 0.13.0 - icon/widget size, hidden labels and badges, edit panel, size probe.
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <execinfo.h>
#import <signal.h>
#import <fcntl.h>
#import <unistd.h>
#import <dlfcn.h>

#define COI_VERSION "0.13.0"

typedef struct { CGSize size; CGFloat scale; CGFloat continuousCornerRadius; } SBIconImageInfo;
typedef struct { unsigned short columns, rows; } SBHIconGridSize;
typedef struct { SBHIconGridSize s[5]; } SBHIconGridSizeClassSizes;   // index = size class - 1

@interface SBApplicationIcon : NSObject @end
@interface SBIcon : NSObject
- (NSUInteger)gridSizeClass;
- (void)setGridSizeClass:(NSUInteger)c;
@end
@interface SBFolderIcon : NSObject @end
@interface SBFolder : NSObject @end
@interface SBIconListView : UIView @end
@interface SBPlaceholderIcon : NSObject
- (instancetype)_initWithNodeIdentifier:(id)identifier icons:(id)icons;
- (NSString *)nodeIdentifier;
@end
@interface SBIconBadgeView : UIView @end
@interface SBIconListGridLayoutConfiguration : NSObject
- (SBIconImageInfo)iconImageInfo;
@end
@interface SBIconView : UIView @end
@interface SBRootFolderController : UIViewController @end
@interface SBIconListModel : NSObject
- (instancetype)initWithFolder:(id)folder gridSize:(SBHIconGridSize)size gridSizeClassSizes:(SBHIconGridSizeClassSizes)sizes;
- (NSArray *)icons;
- (SBHIconGridSize)gridSize;
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes;
- (void)setAllowedGridSizeClasses:(NSUInteger)mask;
- (BOOL)addIcon:(id)icon gridCellInfoOptions:(NSUInteger)o mutationOptions:(NSUInteger)m;
- (id)changeGridSizeClassOfContainedIcon:(id)icon toGridSizeClass:(NSUInteger)c gridCellInfoOptions:(NSUInteger)o;
- (NSUInteger)gridCellIndexForIcon:(id)icon gridCellInfoOptions:(NSUInteger)o;
- (NSUInteger)allowedGridSizeClasses;
- (void)removeIcon:(id)icon;
- (void)setIcons:(NSArray *)icons gridCellInfoOptions:(NSUInteger)o;
@end
@interface NSObject (COIPrivate)
+ (id)sharedInstance;
+ (id)defaultWorkspace;
- (BOOL)openApplicationWithBundleID:(NSString *)bid;
- (void)markIconStateDirty;
- (void)iconManager:(id)manager launchIcon:(id)icon location:(id)location animated:(BOOL)animated completionHandler:(id)completion;
- (void)saveIconStateIfNeeded;
- (void)setIconsNeedLayout;
- (void)layoutIconsIfNeeded;
- (void)_relaunchSpringBoardNow;
- (CGSize)iconImageSize;
@end

static NSString *const kDir = @"/var/mobile/Library/ColorOSIcons";
static NSString *const kReportCopy = @"/var/mobile/Media/Downloads/ColorOSIcons-report.txt";
static NSString *const kSuite = @"com.coloros.icons";

// ---------- state (declared first: -Werror, use-before-declare) ----------
static BOOL gEnabled = YES, gGuardTripped = NO, gResize = YES, gFreeCells = NO, gQuickLaunch = YES, gEditing = NO;
static CGFloat gPx = 95.33, gPy = 105.0, gIconSide = 64.0;
static CGPoint gTouch;
static __weak id gAnimIcon = nil;   // the icon whose size has just changed
static CGSize gAnimFrom;
static BOOL gHideBadges = YES, gHideApp = NO, gHideWidget = NO, gHideFolder = NO, gQuickPanel = YES;
static CGFloat gIconScale = 1.0;      // value shown in the UI
static CGFloat gLayoutScale = 1.0;    // value the layout was built with; changes only on respring
static __thread int gInfoDepth = 0;
static NSMutableSet<NSString *> *gSizes = nil;
static const char *volatile gStep = "start";
#define STEP(s) (gStep = (s))
static NSUInteger gBadgeKills = 0;
static NSMutableArray<NSString *> *gDiag = nil;
static dispatch_queue_t gDiagQ = NULL;
static BOOL gDiagDirty = NO;
static int gCrashFD = -1;
static char gCrashHeader[96];
static NSUncaughtExceptionHandler *gPrevExc = NULL;
static struct sigaction gPrevAct[32];
static const void *kHiddenKey = &kHiddenKey, *kTileKey = &kTileKey, *kSigKey = &kSigKey, *kHandleKey = &kHandleKey,
    *kDimKey = &kDimKey, *kRectsKey = &kRectsKey, *kIdsKey = &kIdsKey;
static void Respring(void);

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
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kSuite];
    id v;
    gEnabled    = (v = [d objectForKey:@"enabled"])          ? [v boolValue] : YES;
    gHideBadges = (v = [d objectForKey:@"hideBadges"])       ? [v boolValue] : YES;
    gHideApp    = [d boolForKey:@"hideAppLabels"];
    gHideWidget = [d boolForKey:@"hideWidgetLabels"];
    gHideFolder = [d boolForKey:@"hideFolderLabels"];
    gQuickPanel = (v = [d objectForKey:@"quickPanel"])       ? [v boolValue] : YES;
    gIconScale  = (v = [d objectForKey:@"iconScale"])        ? [v doubleValue] : 1.0;
    gResize      = (v = [d objectForKey:@"resizeEnabled"])     ? [v boolValue] : YES;
    gFreeCells   = [d boolForKey:@"freeCells"];
    gQuickLaunch = (v = [d objectForKey:@"folderQuickLaunch"]) ? [v boolValue] : YES;
    if (gIconScale < 0.6 || gIconScale > 1.4) gIconScale = 1.0;
}

static NSString *StringFrom(id obj, NSString *selName) {
    SEL s = NSSelectorFromString(selName);
    if (![obj respondsToSelector:s]) return nil;
    id (*f)(id, SEL) = (id (*)(id, SEL))[obj methodForSelector:s];
    id v = f(obj, s);
    return [v isKindOfClass:[NSString class]] ? v : nil;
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

#pragma mark - size and labels

static id Ivar_(id o, const char *name) {
    Ivar iv = class_getInstanceVariable(object_getClass(o), name);
    return iv ? object_getIvar(o, iv) : nil;
}

static void ApplyTile(UIView *iv);
static void ApplyHandle(UIView *iv);
static void ApplySpacer(UIView *iv);
static void ApplyLabel(UIView *iconView) {
    id icon = Obj(iconView, @"icon");
    if (!icon) return;
    BOOL hide = gHideApp;
    if ([icon isKindOfClass:NSClassFromString(@"SBWidgetIcon")]) hide = gHideWidget;
    else if ([icon isKindOfClass:NSClassFromString(@"SBFolderIcon")]) hide = gHideFolder;
    const char *names[2] = { "_labelView", "_labelAccessoryView" };
    for (int i = 0; i < 2; i++) {
        UIView *l = Ivar_(iconView, names[i]);
        if (![l isKindOfClass:[UIView class]]) continue;
        if (hide) {
            l.hidden = YES;
            objc_setAssociatedObject(l, kHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else if (objc_getAssociatedObject(l, kHiddenKey)) {
            l.hidden = NO;
            objc_setAssociatedObject(l, kHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void RefreshTree(UIView *v) {
    if ([v isKindOfClass:NSClassFromString(@"SBIconView")])
        [v setNeedsLayout];
    for (UIView *s in v.subviews) RefreshTree(s);
}

static void RefreshAll(void) {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) RefreshTree(w);
    }
}

%group Labels
%hook SBIconView
- (void)layoutSubviews { %orig; STEP("iconView"); ApplyLabel((UIView *)self); ApplyTile((UIView *)self); ApplySpacer((UIView *)self); ApplyHandle((UIView *)self); }
- (void)didMoveToWindow { %orig; [(UIView *)self setNeedsLayout]; }
%end
%end

// The size is given to the system's own layout, so its animations measure the same size that is on screen.
// Edge rule: an n-cell object grows by the same number of points as a 1x1 icon, a0 * (s - 1).
static void Resize(SBIconImageInfo *info, CGFloat delta, BOOL radiusToo, NSUInteger cls) {
    CGSize old = info->size;
    if (old.width < 30 || old.height < 30) return;
    info->size = CGSizeMake(old.width + delta, old.height + delta);
    if (radiusToo) info->continuousCornerRadius *= info->size.width / old.width;
    @synchronized (gSizes) {
        [gSizes addObject:[NSString stringWithFormat:@"class %lu: %@ -> %@", (unsigned long)cls,
                           NSStringFromCGSize(old), NSStringFromCGSize(info->size)]];
    }
}

#pragma mark - grid size classes

static SBHIconGridSizeClassSizes Patch(SBHIconGridSizeClassSizes z) {
    z.s[3] = (SBHIconGridSize){2, 1};   // class 4: tall 1x2 (probe result)
    z.s[4] = (SBHIconGridSize){1, 2};   // class 5: wide 2x1 (probe result)
    return z;
}
// only pages that already accept small widgets
static NSUInteger Allow(NSUInteger m) { return (m & 2) ? (m | 0x30) : m; }

static BOOL IsLibrary(id o) { return o && [NSStringFromClass([o class]) containsString:@"Library"]; }
static SBHIconGridSizeClassSizes Ones(void) {
    SBHIconGridSizeClassSizes z;
    for (int i = 0; i < 5; i++) z.s[i] = (SBHIconGridSize){1, 1};
    return z;
}

%group LibraryView
%hook SBIconListView
- (SBIconImageInfo)iconImageInfoForGridSizeClass:(NSUInteger)cls { return IsLibrary(self) ? %orig(0) : %orig; }
%end
%end

%group Grid
%hook SBIconListModel
- (SBHIconGridSize)gridSizeForGridSizeClass:(NSUInteger)c { return IsLibrary(Obj(self, @"folder")) ? (SBHIconGridSize){1, 1} : %orig; }
- (id)initWithFolder:(id)f gridSize:(SBHIconGridSize)g gridSizeClassSizes:(SBHIconGridSizeClassSizes)z { return %orig(f, g, Patch(z)); }
- (id)initWithUniqueIdentifier:(id)u folder:(id)f gridSize:(SBHIconGridSize)g gridSizeClassSizes:(SBHIconGridSizeClassSizes)z { return %orig(u, f, g, Patch(z)); }
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return IsLibrary(Obj(self, @"folder")) ? Ones() : Patch(%orig); }
- (NSUInteger)allowedGridSizeClasses { return Allow(%orig); }
- (void)setAllowedGridSizeClasses:(NSUInteger)m { %orig(Allow(m)); }
%end
%hook SBFolder
- (id)initWithDisplayName:(id)n maxListCount:(NSUInteger)c listGridSize:(SBHIconGridSize)g iconGridSizeClassSizes:(SBHIconGridSizeClassSizes)z { return %orig(n, c, g, Patch(z)); }
- (id)initWithUniqueIdentifier:(id)u displayName:(id)n maxListCount:(NSUInteger)c listGridSize:(SBHIconGridSize)g iconGridSizeClassSizes:(SBHIconGridSizeClassSizes)z { return %orig(u, n, c, g, Patch(z)); }
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return IsLibrary(self) ? Ones() : Patch(%orig); }
- (NSUInteger)listAllowedGridSizeClasses { return Allow(%orig); }
%end
%hook SBApplicationIcon
- (NSUInteger)supportedGridSizeClasses { return %orig | 0x33; }
%end
%hook SBFolderIcon
- (NSUInteger)supportedGridSizeClasses { return %orig | 0x33; }
%end
%end

%group Size
%hook SBIconListGridLayoutConfiguration
- (SBIconImageInfo)iconImageInfo {
    if (gInfoDepth > 0) return %orig;
    gInfoDepth++;
    SBIconImageInfo info = %orig;
    gInfoDepth--;
    {
        Resize(&info, info.size.width * (gLayoutScale - 1), YES, 0);
        if (info.size.width >= 40) gIconSide = info.size.width;
    }
    return info;
}
- (SBIconImageInfo)iconImageInfoForGridSizeClass:(NSUInteger)cls {
    if (gInfoDepth > 0) return %orig;   // the native iconImageInfo asks for class 0: answering with a call back recursed forever
    gInfoDepth++;
    SBIconImageInfo info = %orig;
    CGFloat a0 = [self iconImageInfo].size.width;   // native, because depth > 0
    CGFloat px = 0, py = 0;
    if (cls == 4 || cls == 5) {   // our 1x2 and 2x1: built from the native widget sizes
        SBIconImageInfo one = %orig(1), two = %orig(2), three = %orig(3);
        px = (two.size.width - one.size.width) / 2;
        py = (three.size.height - one.size.height) / 2;
        info = one;
    }
    gInfoDepth--;
    if (a0 < 30) return info;
    if (cls == 4 || cls == 5) {
        if (px > 40 && px < 200) gPx = px;
        if (py > 40 && py < 200) gPy = py;
        CGFloat a = a0 * gLayoutScale;
        info.size = cls == 5 ? CGSizeMake(gPx + a, a) : CGSizeMake(a, gPy + a);
        info.continuousCornerRadius = MIN(0.225 * a, 30);
        return info;
    }
    Resize(&info, a0 * (gLayoutScale - 1), cls == 0, cls);
    return info;
}
- (SBHIconGridSizeClassSizes)iconGridSizeClassSizes { return Patch(%orig); }
%end
%end

#pragma mark - notification badges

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
    // free placement: which placeholder icons and fixed-position methods exist on this iOS
    [o appendString:@"\nfree placement:\n"];
    unsigned total = 0;
    Class *all = objc_copyClassList(&total);
    for (unsigned i = 0; i < total; i++) {
        NSString *n = @(class_getName(all[i]));
        BOOL holder = [n hasPrefix:@"SB"] && [n containsString:@"Placeholder"] && [n containsString:@"Icon"];
        BOOL launch = [@[@"SBHIconManager", @"SBIconController", @"SBUIController", @"SBIconView", @"SBApplicationIcon"] containsObject:n]
            || ([n hasPrefix:@"SB"] && [n containsString:@"ZoomAnimator"]);
        if (!holder && !launch && ![n isEqualToString:@"SBIconListModel"]) continue;
        [o appendFormat:@"[%@] : %s\n", n, class_getName(class_getSuperclass(all[i]))];
        unsigned cnt = 0;
        Method *ms = class_copyMethodList(all[i], &cnt);
        for (unsigned k = 0; k < cnt; k++) {
            NSString *sel = NSStringFromSelector(method_getName(ms[k]));
            NSString *low = sel.lowercaseString;
            if (holder || [low containsString:@"placeholder"] || [low containsString:@"fixed"] || [low containsString:@"compact"]
                || (launch && ([low containsString:@"launch"] || [low containsString:@"activat"] || [low containsString:@"zoom"])))
                [o appendFormat:@"  %@  %s\n", sel, method_getTypeEncoding(ms[k])];
        }
        free(ms);
    }
    free(all);
    [o appendString:@"\nsymbols:\n"];
    for (NSString *base in @[@"SBHIconGridSizeClass", @"SBIconGridSizeClass"]) {
        for (NSString *suf in @[@"Default", @"Small", @"Medium", @"Large", @"ExtraLarge", @"NewsLargeTall", @"Invalid", @"Sizes"]) {
            NSString *name = [base stringByAppendingString:suf];
            if (dlsym(RTLD_DEFAULT, name.UTF8String)) [o appendFormat:@"  %@ exists\n", name];
        }
    }
    WriteText(o, @"debug.txt");
}

#pragma mark - stretched tiles

// shape: 1 = 1x1, 2 = wide, 3 = tall, 4 = big
static NSUInteger ClassForShape(int shape) { return shape == 2 ? 5 : shape == 3 ? 4 : shape == 4 ? 1 : 0; }
static int ShapeForClass(NSUInteger c) { return c == 5 ? 2 : c == 4 ? 3 : c == 1 ? 4 : 1; }
static BOOL IsFolder(id i) { return [i isKindOfClass:NSClassFromString(@"SBFolderIcon")]; }
static BOOL IsResizable(id i) { return IsFolder(i) || [i isKindOfClass:NSClassFromString(@"SBApplicationIcon")]; }
static NSString *KeyFor(id icon) {
    if (IsFolder(icon)) {
        id folder = Obj(icon, @"folder");
        return StringFrom(folder, @"uniqueIdentifier") ?: StringFrom(folder, @"displayName");
    }
    return StringFrom(icon, @"applicationBundleID");
}
static CGSize ShapeSize(int shape) {
    CGFloat a = gIconSide;
    return CGSizeMake((shape == 2 || shape == 4) ? gPx + a : a, (shape == 3 || shape == 4) ? gPy + a : a);
}

static UIImage *ImageFor(id icon, CGFloat side) {
    SBIconImageInfo info = { CGSizeMake(side, side), [UIScreen mainScreen].scale, 0 };
    for (NSString *name in @[@"unmaskedIconImageWithInfo:", @"generateIconImageWithInfo:", @"iconImageWithInfo:"]) {
        SEL sel = NSSelectorFromString(name);
        if (![icon respondsToSelector:sel]) continue;
        UIImage *(*f)(id, SEL, SBIconImageInfo) = (UIImage *(*)(id, SEL, SBIconImageInfo))[icon methodForSelector:sel];
        UIImage *img = f(icon, sel, info);
        if (img) return img;
    }
    return nil;
}

static UIColor *EdgeColor(UIImage *img, int row) {
    uint8_t buf[8 * 8 * 4] = {0};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(buf, 8, 8, 8, 32, cs, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c || !img.CGImage) { if (c) CGContextRelease(c); return [UIColor darkGrayColor]; }
    CGContextDrawImage(c, CGRectMake(0, 0, 8, 8), img.CGImage);
    CGContextRelease(c);
    uint8_t *p = buf + row * 32 + 4;
    return [UIColor colorWithRed:p[0] / 255.0 green:p[1] / 255.0 blue:p[2] / 255.0 alpha:1];
}

static NSArray *FolderIcons(id icon) {
    NSMutableArray *all = [NSMutableArray array];
    for (id list in Obj(Obj(icon, @"folder"), @"lists")) [all addObjectsFromArray:Obj(list, @"icons") ?: @[]];
    return all;
}

static void ClearTile(UIView *iv) {
    UIView *t = objc_getAssociatedObject(iv, kTileKey);
    [t removeFromSuperview];
    objc_setAssociatedObject(iv, kTileKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(iv, kSigKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *native = objc_getAssociatedObject(iv, kDimKey);
    native.alpha = 1;
    objc_setAssociatedObject(iv, kDimKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIView *MakeTile(id icon, int shape, CGRect frame, NSMutableArray *rects, NSMutableArray *ids) {
    UIView *tile = [[UIView alloc] initWithFrame:frame];
    tile.userInteractionEnabled = NO;   // system gestures (tap, long press, drag) stay as they are
    tile.layer.cornerRadius = MIN(0.225 * gIconSide, 30);
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    tile.clipsToBounds = YES;
    CGFloat w = frame.size.width, h = frame.size.height, side = MIN(w, h);
    if (!IsFolder(icon)) {
        UIImage *img = ImageFor(icon, shape == 4 ? side : gIconSide);
        CAGradientLayer *g = [CAGradientLayer layer];
        g.frame = tile.bounds;
        g.colors = @[(id)EdgeColor(img, 0).CGColor, (id)EdgeColor(img, 7).CGColor];
        [tile.layer addSublayer:g];
        UIImageView *v = [[UIImageView alloc] initWithFrame:CGRectMake((w - side) / 2, (h - side) / 2, side, side)];
        v.image = img;
        [tile addSubview:v];
        return tile;
    }
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
    blur.frame = tile.bounds;
    [tile addSubview:blur];
    int cols = shape == 3 ? 1 : 3, rows = shape == 2 ? 1 : 3;
    CGFloat cw = w / cols, ch = h / rows, m = MIN(cw, ch) * 0.82;
    NSArray *apps = FolderIcons(icon);
    for (NSUInteger i = 0; i < apps.count && i < (NSUInteger)(cols * rows); i++) {
        CGRect r = CGRectMake((i % cols) * cw + (cw - m) / 2, (i / cols) * ch + (ch - m) / 2, m, m);
        UIImageView *v = [[UIImageView alloc] initWithFrame:r];
        v.image = ImageFor(apps[i], gIconSide);
        v.backgroundColor = v.image ? nil : [UIColor grayColor];
        v.layer.cornerRadius = 0.225 * m;
        v.layer.cornerCurve = kCACornerCurveContinuous;
        v.clipsToBounds = YES;
        [tile addSubview:v];
        [rects addObject:[NSValue valueWithCGRect:CGRectOffset(r, frame.origin.x, frame.origin.y)]];
        [ids addObject:StringFrom(apps[i], @"applicationBundleID") ?: @""];
    }
    return tile;
}

static void Spring(void (^changes)(void)) {
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction animations:changes completion:nil];
}

// Grows (or shrinks) v from the old size to its own, keeping the top left corner.
static void Morph(UIView *v, CGSize from) {
    CGSize to = v.bounds.size;
    if (to.width < 1 || to.height < 1) return;
    v.transform = CGAffineTransformMake(from.width / to.width, 0, 0, from.height / to.height,
                                        (from.width - to.width) / 2, (from.height - to.height) / 2);
    Spring(^{ v.transform = CGAffineTransformIdentity; });
}

static void ApplyTile(UIView *iv) {
    id icon = Obj(iv, @"icon");
    int shape = IsResizable(icon) ? ShapeForClass([(SBIcon *)icon gridSizeClass]) : 1;
    if (shape == 1 || !gResize || gGuardTripped || IsLibrary(iv.superview)) {
        ClearTile(iv);
        UIView *img = Ivar_(iv, "_iconImageView");
        if (icon && icon == gAnimIcon && img) { gAnimIcon = nil; Morph(img, gAnimFrom); }
        return;
    }
    CGSize z = ShapeSize(shape);
    CGRect frame = CGRectMake((iv.bounds.size.width - z.width) / 2, 0, z.width, z.height);
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%@|%d|%@", KeyFor(icon), shape, NSStringFromCGRect(frame)];
    if (IsFolder(icon)) for (id a in FolderIcons(icon)) [sig appendFormat:@",%@", KeyFor(a)];
    UIView *tile = objc_getAssociatedObject(iv, kTileKey);
    if (!tile || ![sig isEqual:objc_getAssociatedObject(iv, kSigKey)]) {
        [tile removeFromSuperview];
        NSMutableArray *rects = [NSMutableArray array], *ids = [NSMutableArray array];
        tile = MakeTile(icon, shape, frame, rects, ids);
        [iv addSubview:tile];
        objc_setAssociatedObject(iv, kTileKey, tile, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(iv, kSigKey, sig, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(iv, kRectsKey, rects, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(iv, kIdsKey, ids, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        Diag([NSString stringWithFormat:@"TILE %@ shape=%d view=%@ tile=%@", KeyFor(icon), shape,
              NSStringFromCGRect(iv.frame), NSStringFromCGRect(frame)]);
    }
    if (icon == gAnimIcon) { gAnimIcon = nil; Morph(tile, gAnimFrom); }
    UIView *native = Ivar_(iv, "_iconImageView");
    native.alpha = 0;
    objc_setAssociatedObject(iv, kDimKey, native, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *close = Ivar_(iv, "_closeBox");
    if (close.superview == iv) [iv bringSubviewToFront:close];
}

#pragma mark - resize

static void Toast(UIWindow *w, NSString *text) {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(w.bounds.size.width / 2 - 100, 60, 200, 36)];
    l.text = text;
    l.textAlignment = NSTextAlignmentCenter;
    l.textColor = [UIColor whiteColor];
    l.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75];
    l.layer.cornerRadius = 18;
    l.clipsToBounds = YES;
    [w addSubview:l];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [l removeFromSuperview]; });
}

static NSUInteger CellsFor(NSUInteger cls) { return cls == 1 ? 4 : cls == 2 ? 8 : cls == 3 ? 16 : (cls == 4 || cls == 5) ? 2 : 1; }

static NSArray *WidgetCells(SBIconListModel *m) {
    NSMutableArray *a = [NSMutableArray array];
    for (id i in [m icons])
        if ([i isKindOfClass:NSClassFromString(@"SBWidgetIcon")]) [a addObject:@([m gridCellIndexForIcon:i gridCellInfoOptions:0])];
    return a;
}

// Every icon still has a cell and every widget is where it was.
static BOOL AllPlaced(SBIconListModel *m, NSArray *widgets, NSArray *before) {
    // iOS moves an overflowing icon to another page: then every icon left here "fits"
    for (id i in before) if ([[m icons] indexOfObjectIdenticalTo:i] == NSNotFound) return NO;
    for (id i in [m icons]) if ([m gridCellIndexForIcon:i gridCellInfoOptions:0] == NSNotFound) return NO;
    return [WidgetCells(m) isEqualToArray:widgets];
}

// Changes the real page, lets other icons move, and puts everything back if that is impossible.
// (0.13.0 tried it on a copy of the page first and refused even with a free cell.)
// Brings evicted icons home: take them off the other pages, then restore this page's order.
static void PutBack(SBIconListModel *m, NSArray *order) {
    for (id other in Obj(Obj(m, @"folder"), @"lists")) {
        if (other == m) continue;
        for (id i in order)
            if ([[(SBIconListModel *)other icons] indexOfObjectIdenticalTo:i] != NSNotFound) {
                Diag([NSString stringWithFormat:@"EVICTED %@ brought back", KeyFor(i)]);
                [(SBIconListModel *)other removeIcon:i];
            }
    }
    if ([m respondsToSelector:@selector(setIcons:gridCellInfoOptions:)]) [m setIcons:order gridCellInfoOptions:0];
}

static BOOL ChangeOnPage(SBIconListModel *m, SBIcon *icon, NSUInteger cls) {
    NSArray *order = [[m icons] copy];
    NSUInteger old = [icon gridSizeClass], used = 0;
    for (id i in order) used += CellsFor([(SBIcon *)i gridSizeClass]);
    NSUInteger need = used - CellsFor(old) + CellsFor(cls), cap = [m gridSize].columns * [m gridSize].rows;
    if (need > cap && CellsFor(cls) > CellsFor(old)) {
        Diag([NSString stringWithFormat:@"NOFIT page full need=%lu cap=%lu", (unsigned long)need, (unsigned long)cap]);
        return NO;
    }
    NSArray *widgets = WidgetCells(m);
    id res = [m changeGridSizeClassOfContainedIcon:icon toGridSizeClass:cls gridCellInfoOptions:0];
    if ([icon gridSizeClass] == cls && AllPlaced(m, widgets, order)) return YES;
    Diag([NSString stringWithFormat:@"FIT retry class=%lu now=%lu result=%d need=%lu cap=%lu", (unsigned long)cls,
          (unsigned long)[icon gridSizeClass], res != nil, (unsigned long)need, (unsigned long)cap]);
    // still the wrong layout: try the icon at earlier places in the order, so that others move after it
    NSUInteger at = [order indexOfObjectIdenticalTo:icon];
    if ([icon gridSizeClass] == cls && at != NSNotFound && [m respondsToSelector:@selector(setIcons:gridCellInfoOptions:)]) {
        for (NSInteger k = (NSInteger)at - 1; k >= 0; k--) {
            NSMutableArray *a = [order mutableCopy];
            [a removeObjectAtIndex:at];
            [a insertObject:icon atIndex:(NSUInteger)k];
            PutBack(m, a);
            if (AllPlaced(m, widgets, order)) return YES;
        }
    }
    [m changeGridSizeClassOfContainedIcon:icon toGridSizeClass:old gridCellInfoOptions:0];
    PutBack(m, order);
    Diag(@"NOFIT no arrangement found");
    return NO;
}

static void SaveIconState(void) {
    id ctl = [NSClassFromString(@"SBIconController") respondsToSelector:@selector(sharedInstance)]
        ? [NSClassFromString(@"SBIconController") sharedInstance] : nil;
    id model = Obj(Obj(ctl, @"iconManager"), @"iconModel");
    if ([model respondsToSelector:@selector(markIconStateDirty)]) [model markIconStateDirty];
    if ([model respondsToSelector:@selector(saveIconStateIfNeeded)]) [model saveIconStateIfNeeded];
}

static BOOL Resize_(UIView *list, SBIcon *icon, int shape) {
    SBIconListModel *model = Obj(list, @"model");
    NSUInteger cls = ClassForShape(shape);
    if (!model || [icon gridSizeClass] == cls) return YES;
    if (!([model allowedGridSizeClasses] & 2)) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:Path(@"IconState.backup.plist")])
        [fm copyItemAtPath:@"/var/mobile/Library/SpringBoard/IconState.plist" toPath:Path(@"IconState.backup.plist") error:nil];
    NSMapTable *centers = [NSMapTable strongToStrongObjectsMapTable];
    for (UIView *v in list.subviews) [centers setObject:[NSValue valueWithCGPoint:v.center] forKey:v];
    gAnimFrom = ShapeSize(ShapeForClass([icon gridSizeClass]));
    gAnimIcon = icon;
    BOOL done = ChangeOnPage(model, icon, cls);
    if (!done) gAnimIcon = nil;
    Diag([NSString stringWithFormat:@"RESIZE %@ shape=%d class=%lu done=%d", KeyFor(icon), shape,
          (unsigned long)[icon gridSizeClass], done]);
    if (!done) return NO;
    if ([list respondsToSelector:@selector(setIconsNeedLayout)]) [(NSObject *)list setIconsNeedLayout];
    if ([list respondsToSelector:@selector(layoutIconsIfNeeded)]) [(NSObject *)list layoutIconsIfNeeded];
    SaveIconState();
    RefreshAll();
    // the other icons glide from their old places
    for (UIView *v in list.subviews) {
        NSValue *was = [centers objectForKey:v];
        CGPoint to = v.center;
        if (!was || CGPointEqualToPoint([was CGPointValue], to)) continue;
        v.center = [was CGPointValue];
        Spring(^{ v.center = to; });
    }
    return YES;
}

static void Remember(id icon, int shape) {
    NSString *key = KeyFor(icon);
    if (!key) return;
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kSuite];
    NSMutableDictionary *m = [([d dictionaryForKey:@"sizes"] ?: @{}) mutableCopy];
    m[key] = shape == 1 ? nil : @(shape);
    [d setObject:m forKey:@"sizes"];
}

static void Reapply(void) {
    STEP("reapply");
    NSDictionary *sizes = [[[NSUserDefaults alloc] initWithSuiteName:kSuite] dictionaryForKey:@"sizes"];
    if (!sizes.count) return;
    NSMutableArray *lists = [NSMutableArray array];
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) Walk(w, NSClassFromString(@"SBIconListView"), lists);
    }
    for (UIView *lv in lists) {
        for (id icon in [[(SBIconListModel *)Obj(lv, @"model") icons] copy]) {
            NSString *key = IsResizable(icon) ? KeyFor(icon) : nil;
            if (!key || !sizes[key]) continue;
            // with the guard tripped or resizing switched off everything goes back to 1x1
            Resize_(lv, icon, (gGuardTripped || !gResize) ? 1 : [sizes[key] intValue]);
        }
    }
}

#pragma mark - white arc

@interface COIHandle : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIView *iconView;
@property (nonatomic, strong) CAShapeLayer *arc;
@property (nonatomic, strong) CAShapeLayer *outline;
@property (nonatomic, assign) int shape;
@end

@implementation COIHandle
- (instancetype)initWithFrame:(CGRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    CGFloat r = MIN(0.225 * gIconSide, 30), c = f.size.width / 2;
    _arc = [CAShapeLayer layer];
    _arc.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(c - r, c - r) radius:r + 1 startAngle:0.1 endAngle:M_PI_2 - 0.1 clockwise:YES].CGPath;
    _arc.strokeColor = [UIColor whiteColor].CGColor;
    _arc.fillColor = nil;
    _arc.lineWidth = 5;
    _arc.lineCap = kCALineCapRound;
    _arc.shadowOpacity = 0.4;
    _arc.shadowOffset = CGSizeZero;
    [self.layer addSublayer:_arc];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)];
    pan.delegate = self;
    [self addGestureRecognizer:pan];
    return self;
}
// The page scroll and the icon drag wait until this pan fails.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)o { return YES; }
- (void)pan:(UIPanGestureRecognizer *)g {
    STEP("drag");
    UIView *iv = self.iconView;
    UIWindow *win = iv.window;
    id icon = Obj(iv, @"icon");
    if (!win || !icon) return;
    int start = ShapeForClass([(SBIcon *)icon gridSizeClass]);
    CGSize now = ShapeSize(start);
    CGPoint origin = [iv convertPoint:CGPointMake((iv.bounds.size.width - now.width) / 2, 0) toView:win];
    if (g.state == UIGestureRecognizerStateBegan) {
        self.shape = start;
        self.outline = [CAShapeLayer layer];
        self.outline.strokeColor = [UIColor whiteColor].CGColor;
        self.outline.fillColor = [UIColor colorWithWhite:1 alpha:0.2].CGColor;
        self.outline.lineWidth = 2;
        [win.layer addSublayer:self.outline];
        Diag([NSString stringWithFormat:@"DRAG begin %@ shape=%d", KeyFor(icon), start]);
    }
    CGPoint t = [g translationInView:win];
    BOOL wide = (start == 2 || start == 4) ? t.x > -gPx / 2 : t.x > gPx / 3;
    BOOL tall = (start == 3 || start == 4) ? t.y > -gPy / 2 : t.y > gPy / 3;
    int shape = wide && tall ? 4 : wide ? 2 : tall ? 3 : 1;
    if (shape != self.shape) [[UISelectionFeedbackGenerator new] selectionChanged];
    self.shape = shape;
    CGSize z = ShapeSize(shape);
    self.outline.path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(origin.x, origin.y, z.width, z.height)
                                                   cornerRadius:MIN(0.225 * gIconSide, 30)].CGPath;
    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        [self.outline removeFromSuperlayer];
        self.outline = nil;
        UIView *list = iv.superview;
        Diag([NSString stringWithFormat:@"DRAG end %@ shape=%d", KeyFor(icon), shape]);
        if (g.state != UIGestureRecognizerStateEnded || shape == start) return;
        if (Resize_(list, icon, shape)) Remember(icon, shape);
        else Toast(win, @"Нет места");
    }
}
@end

static void ApplyHandle(UIView *iv) {
    COIHandle *h = objc_getAssociatedObject(iv, kHandleKey);
    id icon = Obj(iv, @"icon");
    BOOL show = gEditing && gResize && !gGuardTripped && IsResizable(icon)
        && [NSStringFromClass([iv.superview class]) isEqualToString:@"SBIconListView"]
        && ([(SBIconListModel *)Obj(iv.superview, @"model") allowedGridSizeClasses] & 2);
    if (!show) {
        [h removeFromSuperview];
        objc_setAssociatedObject(iv, kHandleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    CGSize z = ShapeSize(ShapeForClass([(SBIcon *)icon gridSizeClass]));
    CGRect f = CGRectMake((iv.bounds.size.width + z.width) / 2 - 36, z.height - 36, 72, 72);
    if (!h) {
        h = [[COIHandle alloc] initWithFrame:f];
        h.iconView = iv;
        objc_setAssociatedObject(iv, kHandleKey, h, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [iv addSubview:h];
    }
    h.frame = f;
    [iv bringSubviewToFront:h];
}

#pragma mark - folder zoom

static BOOL gStretchedZoom = NO;   // the last tapped folder is a stretched one

%group FolderZoom
%hook SBFolderIconZoomAnimator
- (CGPoint)_targetIconScaleForZoomFraction:(double)f {
    CGPoint r = %orig;
    if (gStretchedZoom && (f <= 0.001 || f >= 0.999))
        Diag([NSString stringWithFormat:@"ZOOM fraction=%.0f scale=%@", f, NSStringFromCGPoint(r)]);
    return r;
}
- (CGRect)_zoomedFrame {
    CGRect r = %orig;
    if (gStretchedZoom) Diag([NSString stringWithFormat:@"ZOOM frame=%@", NSStringFromCGRect(r)]);
    return r;
}
%end
%end

#pragma mark - empty cells (beta): invisible placeholder icons that are dragged like any icon

static NSString *const kSpacer = @"coi.spacer.";

static BOOL IsSpacer(id icon) {
    return [icon isKindOfClass:NSClassFromString(@"SBPlaceholderIcon")]
        && [[(SBPlaceholderIcon *)icon nodeIdentifier] hasPrefix:kSpacer];
}

static id NewSpacer(void) {
    NSString *ident = [kSpacer stringByAppendingString:[NSUUID UUID].UUIDString];
    return [[NSClassFromString(@"SBPlaceholderIcon") alloc] _initWithNodeIdentifier:ident icons:@[]];
}

static NSArray *PageViews(void) {
    NSMutableArray *all = [NSMutableArray array], *pages = [NSMutableArray array];
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) Walk(w, NSClassFromString(@"SBIconListView"), all);
    }
    for (UIView *lv in all)
        if ([NSStringFromClass([lv class]) isEqualToString:@"SBIconListView"]
            && ([(SBIconListModel *)Obj(lv, @"model") allowedGridSizeClasses] & 2)) [pages addObject:lv];
    return pages;
}

static void Relayout(UIView *list) {
    if ([list respondsToSelector:@selector(setIconsNeedLayout)]) [(NSObject *)list setIconsNeedLayout];
    if ([list respondsToSelector:@selector(layoutIconsIfNeeded)]) [(NSObject *)list layoutIconsIfNeeded];
    RefreshAll();
}

// Remember where the empty cells are: page id -> positions in the page's icon order.
static void SaveSpacers(void) {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kSuite];
    NSMutableDictionary *m = [([d dictionaryForKey:@"spacers"] ?: @{}) mutableCopy];
    for (UIView *lv in PageViews()) {
        SBIconListModel *model = Obj(lv, @"model");
        NSString *page = StringFrom(model, @"uniqueIdentifier");
        if (!page) continue;
        NSMutableArray *at = [NSMutableArray array];
        NSArray *icons = [model icons];
        for (NSUInteger i = 0; i < icons.count; i++) if (IsSpacer(icons[i])) [at addObject:@(i)];
        m[page] = at.count ? at : nil;
    }
    [d setObject:m forKey:@"spacers"];
}

static void RestoreSpacers(void) {
    if (!gFreeCells || gGuardTripped) return;
    STEP("restoreSpacers");
    NSDictionary *m = [[[NSUserDefaults alloc] initWithSuiteName:kSuite] dictionaryForKey:@"spacers"];
    for (UIView *lv in PageViews()) {
        SBIconListModel *model = Obj(lv, @"model");
        NSString *page = StringFrom(model, @"uniqueIdentifier");
        NSArray *at = page ? m[page] : nil;
        NSMutableArray *icons = [[model icons] mutableCopy];
        BOOL present = NO;
        for (id i in icons) present = present || IsSpacer(i);
        if (!at.count || present || ![model respondsToSelector:@selector(setIcons:gridCellInfoOptions:)]) continue;
        NSArray *order = [icons copy], *widgets = WidgetCells(model);
        for (NSNumber *n in at) {
            id sp = NewSpacer();
            if (sp) [icons insertObject:sp atIndex:MIN(n.unsignedIntegerValue, icons.count)];
        }
        [model setIcons:icons gridCellInfoOptions:0];
        if (!AllPlaced(model, widgets, order)) PutBack(model, order);
        Relayout(lv);
    }
}

static void AddSpacer(UIWindow *win) {
    STEP("addSpacer");
    Diag([NSString stringWithFormat:@"SPACER tap pages=%lu", (unsigned long)PageViews().count]);
    for (UIView *lv in PageViews()) {
        CGFloat mid = CGRectGetMidX([lv convertRect:lv.bounds toView:win]);
        if (mid < 0 || mid > win.bounds.size.width) continue;   // only the page on screen
        SBIconListModel *model = Obj(lv, @"model");
        @try {
            NSArray *order = [[model icons] copy], *widgets = WidgetCells(model);
            NSFileManager *fm = [NSFileManager defaultManager];
            if (![fm fileExistsAtPath:Path(@"IconState.backup.plist")])
                [fm copyItemAtPath:@"/var/mobile/Library/SpringBoard/IconState.plist" toPath:Path(@"IconState.backup.plist") error:nil];
            id sp = NewSpacer();
            BOOL added = sp && [model addIcon:sp gridCellInfoOptions:0 mutationOptions:0];
            Diag([NSString stringWithFormat:@"SPACER add=%d", added]);
            if (!added || !AllPlaced(model, widgets, order)) {
                if (added) PutBack(model, order);
                Toast(win, @"Нет места");
            }
            Relayout(lv);
        } @catch (NSException *e) {
            Diag([NSString stringWithFormat:@"ERROR spacer %@: %@", e.name, e.reason]);
            Toast(win, @"Не получилось");
        }
        return;
    }
}

static void RemoveSpacers(void) {
    for (UIView *lv in PageViews()) {
        SBIconListModel *model = Obj(lv, @"model");
        if (![model respondsToSelector:@selector(removeIcon:)]) continue;
        for (id i in [[model icons] copy]) if (IsSpacer(i)) [model removeIcon:i];
        Relayout(lv);
    }
    SaveSpacers();
}

static const void *kDashKey = &kDashKey;

static void ApplySpacer(UIView *iv) {
    UIView *dash = objc_getAssociatedObject(iv, kDashKey);
    UIView *native = Ivar_(iv, "_iconImageView"), *label = Ivar_(iv, "_labelView");
    if (!IsSpacer(Obj(iv, @"icon"))) {
        if (!dash) return;   // the view was never a spacer
        [dash removeFromSuperview];
        objc_setAssociatedObject(iv, kDashKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        native.alpha = 1;
        label.alpha = 1;
        return;
    }
    native.alpha = 0;
    label.alpha = 0;
    if (!dash) {
        dash = [[UIView alloc] initWithFrame:CGRectZero];
        dash.userInteractionEnabled = NO;
        dash.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.6].CGColor;
        dash.layer.borderWidth = 1.5;
        dash.layer.cornerRadius = 14;
        objc_setAssociatedObject(iv, kDashKey, dash, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [iv addSubview:dash];
    }
    dash.frame = CGRectMake((iv.bounds.size.width - gIconSide) / 2, 0, gIconSide, gIconSide);
    dash.hidden = !gEditing;
}

#pragma mark - launch from a stretched folder

%group Touch
%hook SBIconView
// the arc's area reaches outside the icon, so it has to be offered to touches explicitly
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)event {
    UIView *h = objc_getAssociatedObject(self, kHandleKey);
    if (h && !h.hidden && CGRectContainsPoint(h.frame, p)) return h;
    return %orig;
}
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    gTouch = [(UITouch *)[touches anyObject] locationInView:(UIView *)self];
    %orig;
}
%end
%end

%group Taps
%hook SBHIconManager
- (void)iconTapped:(id)iconView {
    STEP("iconTapped");
    UIView *iv = iconView;
    if ([iv isKindOfClass:[UIView class]] && IsSpacer(Obj(iv, @"icon"))) return;   // nothing to open
    if ([iv isKindOfClass:[UIView class]] && IsFolder(Obj(iv, @"icon")))
        gStretchedZoom = gResize && ShapeForClass([(SBIcon *)Obj(iv, @"icon") gridSizeClass]) != 1;
    if (gQuickLaunch && !gEditing && [iv isKindOfClass:[UIView class]] && objc_getAssociatedObject(iv, kTileKey) && IsFolder(Obj(iv, @"icon"))) {
        NSArray *rects = objc_getAssociatedObject(iv, kRectsKey), *ids = objc_getAssociatedObject(iv, kIdsKey);
        for (NSUInteger i = 0; i < rects.count && i < ids.count; i++) {
            if (![ids[i] length] || !CGRectContainsPoint([rects[i] CGRectValue], gTouch)) continue;
            Diag([NSString stringWithFormat:@"QUICKLAUNCH %@", ids[i]]);
            NSString *bid = ids[i];
            Class ctlClass = NSClassFromString(@"SBIconController");
            id ctl = [ctlClass respondsToSelector:@selector(sharedInstance)] ? [ctlClass sharedInstance] : nil;
            if ([ctl respondsToSelector:@selector(iconManager:launchIcon:location:animated:completionHandler:)]) {
                for (id app in FolderIcons(Obj(iv, @"icon")))
                    if ([KeyFor(app) isEqualToString:bid]) {
                        [ctl iconManager:self launchIcon:app location:StringFrom(iv, @"location") ?: @"SBIconLocationRoot"
                                animated:YES completionHandler:nil];
                        return;
                    }
            }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                [[NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace] openApplicationWithBundleID:bid];
            });
            return;
        }
    }
    %orig;
}
%end
%end

#pragma mark - quick panel

@interface COIPanel : UIView
@property (nonatomic, strong) UIVisualEffectView *card;
@property (nonatomic, strong) UIButton *handle;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UILabel *value;
@property (nonatomic, strong) UISwitch *names;
@end

@implementation COIPanel
- (UILabel *)label:(NSString *)text frame:(CGRect)f {
    UILabel *l = [[UILabel alloc] initWithFrame:f];
    l.text = text;
    l.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [self.card.contentView addSubview:l];
    return l;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    CGFloat w = frame.size.width;
    _card = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    _card.frame = CGRectMake(0, 26, w, frame.size.height - 26);
    _card.layer.cornerRadius = 22;
    _card.clipsToBounds = YES;
    [self addSubview:_card];
    _handle = [UIButton buttonWithType:UIButtonTypeCustom];
    _handle.frame = CGRectMake(w / 2 - 40, 0, 80, 26);
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(20, 10, 40, 6)];
    bar.backgroundColor = [UIColor whiteColor];
    bar.layer.cornerRadius = 3;
    bar.userInteractionEnabled = NO;
    [_handle addSubview:bar];
    [_handle addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_handle];

    [self label:@"Размер" frame:CGRectMake(18, 14, 80, 30)];
    _slider = [[UISlider alloc] initWithFrame:CGRectMake(92, 14, w - 164, 30)];
    _slider.minimumValue = 0.6;
    _slider.maximumValue = 1.4;
    _slider.value = gIconScale;
    [_slider addTarget:self action:@selector(slide) forControlEvents:UIControlEventValueChanged];
    [_card.contentView addSubview:_slider];
    _value = [self label:@"" frame:CGRectMake(w - 62, 14, 50, 30)];
    [self label:@"Скрыть названия" frame:CGRectMake(18, 56, 180, 31)];
    _names = [[UISwitch alloc] initWithFrame:CGRectMake(w - 69, 56, 51, 31)];
    _names.on = gHideApp && gHideWidget && gHideFolder;
    [_names addTarget:self action:@selector(switchNames) forControlEvents:UIControlEventValueChanged];
    [_card.contentView addSubview:_names];
    UIButton *apply = [UIButton buttonWithType:UIButtonTypeSystem];
    apply.frame = CGRectMake(18, 100, w - 36, 36);
    [apply setTitle:@"Применить" forState:UIControlStateNormal];
    apply.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    [apply addTarget:self action:@selector(apply) forControlEvents:UIControlEventTouchUpInside];
    [_card.contentView addSubview:apply];
    if (gFreeCells) {
        NSArray *titles = @[@"+ Пустая ячейка", @"Убрать пустые"];
        SEL actions[2] = { @selector(addCell), @selector(removeCells) };
        for (int i = 0; i < 2; i++) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
            b.frame = CGRectMake(18 + i * (w - 36) / 2, 140, (w - 36) / 2, 34);
            [b setTitle:titles[i] forState:UIControlStateNormal];
            [b addTarget:self action:actions[i] forControlEvents:UIControlEventTouchUpInside];
            [_card.contentView addSubview:b];
        }
    }
    [self showValue];
    return self;
}
- (void)addCell { [self setCollapsed:YES]; AddSpacer(self.window); }
- (void)removeCells { RemoveSpacers(); }
- (void)showValue { self.value.text = [NSString stringWithFormat:@"%.2f", self.slider.value]; }
- (void)slide { gIconScale = self.slider.value; [self showValue]; }
- (void)switchNames { gHideApp = gHideWidget = gHideFolder = self.names.on; RefreshAll(); }
- (void)apply {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kSuite];
    [d setDouble:gIconScale forKey:@"iconScale"];
    [d setBool:gHideApp forKey:@"hideAppLabels"];
    [d setBool:gHideWidget forKey:@"hideWidgetLabels"];
    [d setBool:gHideFolder forKey:@"hideFolderLabels"];
    [d synchronize];
    Diag([NSString stringWithFormat:@"PANEL apply scale=%.2f", gIconScale]);
    if (fabs(gIconScale - gLayoutScale) >= 0.01) Respring();
    else [self setCollapsed:YES];
}
- (void)setCollapsed:(BOOL)c {
    CGFloat H = self.superview.bounds.size.height, bottom = self.superview.safeAreaInsets.bottom;
    CGRect f = self.frame;
    f.origin.y = c ? H - 26 : H - f.size.height - MAX(bottom, 8);
    self.card.hidden = c;
    self.frame = f;
    self.tag = c;
}
- (void)toggle { [self setCollapsed:!self.tag]; }
// Only the handle and the card take touches.
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)e {
    return CGRectContainsPoint(self.handle.frame, p) || (!self.card.hidden && CGRectContainsPoint(self.card.frame, p));
}
@end

static COIPanel *gPanel = nil;

@interface COICellButton : UIButton @end
@implementation COICellButton
- (void)add { AddSpacer(self.window); }
@end
static COICellButton *gCellButton = nil;

static void ShowPanel(UIViewController *vc, BOOL show) {
    BOOL wasShown = gPanel != nil;
    [gPanel removeFromSuperview];
    gPanel = nil;
    [gCellButton removeFromSuperview];
    gCellButton = nil;
    if (show && gFreeCells && !gGuardTripped && vc.view.window) {
        UIWindow *w = vc.view.window;
        gCellButton = [COICellButton buttonWithType:UIButtonTypeCustom];
        gCellButton.frame = CGRectMake(w.bounds.size.width / 2 - 80, MAX(w.safeAreaInsets.top - 32, 14), 160, 30);
        gCellButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.35];
        gCellButton.layer.cornerRadius = 15;
        gCellButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        [gCellButton setTitle:@"+ Пустая ячейка" forState:UIControlStateNormal];
        [gCellButton addTarget:gCellButton action:@selector(add) forControlEvents:UIControlEventTouchUpInside];
        [w addSubview:gCellButton];
    }
    if (!show) {
        if (wasShown) { LoadPrefs(); RefreshAll(); }   // drop changes that were not applied
        return;
    }
    UIWindow *win = vc.view.window;
    if (!gQuickPanel || !win) return;
    gPanel = [[COIPanel alloc] initWithFrame:CGRectMake(10, 0, win.bounds.size.width - 20, gFreeCells ? 212 : 172)];
    [win addSubview:gPanel];
    [gPanel setCollapsed:YES];
}

static void BuildReport(void) {
    dispatch_sync(gDiagQ, ^{ DiagFlushLocked(); });
    NSMutableString *o = [NSMutableString stringWithFormat:@"##### ColorOSIcons report %s #####\n%@\niOS %@\n",
        COI_VERSION, [NSDate date], [UIDevice currentDevice].systemVersion];
    [o appendFormat:@"enabled=%d iconScale=%.2f hideBadges=%d hideLabels app=%d widget=%d folder=%d panel=%d freeCells=%d guardTripped=%d\n",
        gEnabled, gIconScale, gHideBadges, gHideApp, gHideWidget, gHideFolder, gQuickPanel, gFreeCells, gGuardTripped];
    [o appendFormat:@"badgesHidden=%lu layoutScale=%.2f\n", (unsigned long)gBadgeKills, gLayoutScale];
    @synchronized (gSizes) {
        [o appendFormat:@"layout sizes:\n%@\n", [gSizes.allObjects componentsJoinedByString:@"\n"]];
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

#pragma mark - event hooks

%group Editing
%hook SBRootFolderController
- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
    %orig;
    STEP("setEditing");
    Diag([NSString stringWithFormat:@"EDITING %d", editing]);
    if (gEditing && !editing && gFreeCells) SaveSpacers();
    gEditing = editing;
    RefreshAll();
    ShowPanel((UIViewController *)self, editing);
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

// Ours only if our dylib is near the top of the crash stack, not merely somewhere below system code.
static BOOL CrashIsOurs(NSString *log) {
    for (NSString *line in [log componentsSeparatedByString:@"\n"]) {
        NSArray *p = [line componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (p.count && [p[0] length] && [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:[p[0] characterAtIndex:0]]
            && [p[0] integerValue] < 6 && [line containsString:@"ColorOSIcons.dylib"]) return YES;
    }
    return NO;
}

static void StartGuard(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *s = [NSString stringWithContentsOfFile:Path(@"crash.txt") encoding:NSUTF8StringEncoding error:nil];
    if (s.length) {
        [fm removeItemAtPath:Path(@"crash_saved.txt") error:nil];
        [fm moveItemAtPath:Path(@"crash.txt") toPath:Path(@"crash_saved.txt") error:nil];
    }
    gGuardTripped = [fm fileExistsAtPath:Path(@".disabled")];
    if (!gGuardTripped && s.length && CrashIsOurs(s)) {
        WriteText(@"crash inside ColorOSIcons", @".disabled");
        gGuardTripped = YES;
    }
    // the previous start did not live 45 s (a stack overflow leaves no crash.txt), turn the size hooks off
    NSInteger starts = [[NSString stringWithContentsOfFile:Path(@"starts-" @COI_VERSION) encoding:NSUTF8StringEncoding error:nil] integerValue] + 1;
    WriteText([NSString stringWithFormat:@"%ld", (long)starts], @"starts-" @COI_VERSION);
    if (starts >= 2 && !gGuardTripped) {
        WriteText(@"restart loop", @".disabled");
        gGuardTripped = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [[NSFileManager defaultManager] removeItemAtPath:Path(@"starts-" @COI_VERSION) error:nil];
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

static void Respring(void) {
    Diag(@"RESPRING");
    dispatch_sync(gDiagQ, ^{ DiagFlushLocked(); });
    [[NSFileManager defaultManager] removeItemAtPath:Path(@"starts-" @COI_VERSION) error:nil];
    UIApplication *app = [UIApplication sharedApplication];
    if ([app respondsToSelector:@selector(_relaunchSpringBoardNow)]) [(NSObject *)app _relaunchSpringBoardNow];
    else exit(0);
}

static BOOL Has(Class c, NSString *sel) { return c && [c instancesRespondToSelector:NSSelectorFromString(sel)]; }

%ctor {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:kDir withIntermediateDirectories:YES attributes:nil error:nil];
        // leftovers of old versions that polluted the report
        for (NSString *n in @[@"overlay.txt", @"snapshot_pass.txt", @".starting"]) [fm removeItemAtPath:Path(n) error:nil];
        NSString *old = [NSString stringWithContentsOfFile:Path(@"crash_saved.txt") encoding:NSUTF8StringEncoding error:nil];
        if ([old containsString:@"v0.8."]) [fm removeItemAtPath:Path(@"crash_saved.txt") error:nil];
        gDiag = [NSMutableArray array];
        gDiagQ = dispatch_queue_create("com.coloros.icons.diag", DISPATCH_QUEUE_SERIAL);
        gSizes = [NSMutableSet set];
        LoadPrefs();
        StartGuard();
        gLayoutScale = gGuardTripped ? 1.0 : gIconScale;
        Diag([NSString stringWithFormat:@"START " COI_VERSION " enabled=%d guardTripped=%d iOS %@",
              gEnabled, gGuardTripped, [UIDevice currentDevice].systemVersion]);

        int token;
        notify_register_dispatch("com.coloros.icons/reload", &token, dispatch_get_main_queue(), ^(int t) { LoadPrefs(); RefreshAll(); });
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
            if (st == 0) { Reapply(); RestoreSpacers(); SnapshotLater(@"unlock", 1.5); }
        });
        SnapshotLater(@"start", 12.0);

        if (!gEnabled) return;

        Class app = NSClassFromString(@"SBApplicationIcon");
        Class icon = NSClassFromString(@"SBIcon"), folder = NSClassFromString(@"SBFolderIcon");
        if (NSClassFromString(@"SBIconView")) { %init(Labels); }
        Class layout = NSClassFromString(@"SBIconListGridLayoutConfiguration");
        if (gHideBadges) {
            if (NSClassFromString(@"SBIconBadgeView")) { %init(BadgeView); }
            if (Has(icon, @"badgeNumberOrString")) { %init(BadgeIcon); }
            if (Has(app, @"badgeNumberOrString")) { %init(BadgeApp); }
            if (Has(folder, @"badgeNumberOrString")) { %init(BadgeFolder); }
        }
        Class model = NSClassFromString(@"SBIconListModel");
        BOOL grid = Has(model, @"initWithFolder:gridSize:gridSizeClassSizes:") && Has(model, @"changeGridSizeClassOfContainedIcon:toGridSizeClass:gridCellInfoOptions:")
            && Has(layout, @"iconImageInfoForGridSizeClass:") && Has(layout, @"iconGridSizeClassSizes");
        grid = grid && !gGuardTripped;
        if (grid) { %init(Grid); %init(Size); }
        else Diag(@"grid hooks not installed");
        if (Has(NSClassFromString(@"SBIconView"), @"touchesBegan:withEvent:")) { %init(Touch); }
        if (Has(NSClassFromString(@"SBHIconManager"), @"iconTapped:")) { %init(Taps); }
        if (grid && Has(NSClassFromString(@"SBFolderIconZoomAnimator"), @"_targetIconScaleForZoomFraction:")
            && Has(NSClassFromString(@"SBFolderIconZoomAnimator"), @"_zoomedFrame")) { %init(FolderZoom); }
        if (grid && Has(NSClassFromString(@"SBIconListView"), @"iconImageInfoForGridSizeClass:")) { %init(LibraryView); }
        Class holder = NSClassFromString(@"SBPlaceholderIcon");
        if (!Has(holder, @"_initWithNodeIdentifier:icons:") || !Has(holder, @"nodeIdentifier")) gFreeCells = NO;
        for (int k = 0; grid && k < 2; k++)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (k ? 12 : 4) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ Reapply(); RestoreSpacers(); });
        if (Has(NSClassFromString(@"SBRootFolderController"), @"setEditing:animated:")) { %init(Editing); }
    }
}
