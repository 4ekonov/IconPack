// ColorOSIcons 0.10.0 - icon/widget size, hidden labels and badges, edit panel, size probe.
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <execinfo.h>
#import <signal.h>
#import <fcntl.h>
#import <unistd.h>
#import <dlfcn.h>

#define COI_VERSION "0.10.0"

typedef struct { unsigned short columns, rows; } SBHIconGridSize;
typedef struct { SBHIconGridSize s[5]; } SBHIconGridSizeClassSizes;   // index = size class - 1

@interface SBApplicationIcon : NSObject @end
@interface SBIcon : NSObject
- (NSUInteger)gridSizeClass;
- (void)setGridSizeClass:(NSUInteger)c;
@end
@interface SBFolderIcon : NSObject @end
@interface SBIconBadgeView : UIView @end
@interface SBIconImageView : UIView @end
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
@end
@interface NSObject (COIPrivate)
- (void)_relaunchSpringBoardNow;
- (CGSize)iconImageSize;
@end

static NSString *const kDir = @"/var/mobile/Library/ColorOSIcons";
static NSString *const kReportCopy = @"/var/mobile/Media/Downloads/ColorOSIcons-report.txt";
static NSString *const kSuite = @"com.coloros.icons";

// ---------- state (declared first: -Werror, use-before-declare) ----------
static BOOL gEnabled = YES, gGuardTripped = NO, gProbing = NO;
static BOOL gHideBadges = YES, gHideApp = NO, gHideWidget = NO, gHideFolder = NO, gQuickPanel = YES;
static CGFloat gIconScale = 1.0;
static const char *volatile gStep = "start";
#define STEP(s) (gStep = (s))
static NSUInteger gBadgeKills = 0, gWidgetScaled = 0;
static NSMutableArray<NSString *> *gDiag = nil;
static dispatch_queue_t gDiagQ = NULL;
static BOOL gDiagDirty = NO;
static int gCrashFD = -1;
static char gCrashHeader[96];
static NSUncaughtExceptionHandler *gPrevExc = NULL;
static struct sigaction gPrevAct[32];
static const void *kScaledKey = &kScaledKey, *kHiddenKey = &kHiddenKey;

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

// Sets or removes only the transform we set ourselves.
static void SetScale(UIView *v, CGFloat sx, CGFloat sy) {
    BOOL want = fabs(sx - 1) > 0.005 || fabs(sy - 1) > 0.005;
    if (want) v.transform = CGAffineTransformMakeScale(sx, sy);
    else if (objc_getAssociatedObject(v, kScaledKey)) v.transform = CGAffineTransformIdentity;
    objc_setAssociatedObject(v, kScaledKey, want ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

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

// Edge rule: an n-cell object grows by the same number of points as a 1x1 icon, a0 * (s - 1).
static void ApplyWidgetScale(UIView *iconView) {
    if (gGuardTripped || ![Obj(iconView, @"icon") isKindOfClass:NSClassFromString(@"SBWidgetIcon")]) return;
    UIView *list = iconView.superview;
    if (![NSStringFromClass([list class]) isEqualToString:@"SBIconListView"]) return;
    UIViewController *vc = Obj(iconView, @"customIconImageViewController");
    UIView *content = vc.isViewLoaded ? vc.view : Ivar_(iconView, "_iconImageView");
    while (content && content.superview != iconView) content = content.superview;
    if (!content) return;
    CGFloat w = content.bounds.size.width, h = content.bounds.size.height;
    if (w < 100 || h < 100) return;
    CGFloat a0 = [list respondsToSelector:@selector(iconImageSize)] ? [(NSObject *)list iconImageSize].width : 64;
    if (a0 < 40 || a0 > 100) a0 = 64;
    CGFloat d = a0 * (gIconScale - 1);
    SetScale(content, (w + d) / w, (h + d) / h);
    gWidgetScaled++;
}

static void ApplyIconScale(UIView *v) {
    CGSize s = v.bounds.size;
    if (gGuardTripped || s.width <= 20 || s.width > 100 || fabs(s.width - s.height) >= 2) return;
    SetScale(v, gIconScale, gIconScale);
}

static void RefreshTree(UIView *v) {
    if ([v isKindOfClass:NSClassFromString(@"SBIconView")] || [v isKindOfClass:NSClassFromString(@"SBIconImageView")])
        [v setNeedsLayout];
    for (UIView *s in v.subviews) RefreshTree(s);
}

static void RefreshAll(void) {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) RefreshTree(w);
    }
}

%group Size
%hook SBIconImageView
- (void)layoutSubviews { %orig; STEP("iconScale"); ApplyIconScale((UIView *)self); }
%end
%hook SBIconView
- (void)layoutSubviews { %orig; STEP("iconView"); ApplyLabel((UIView *)self); ApplyWidgetScale((UIView *)self); }
- (void)didMoveToWindow { %orig; [(UIView *)self setNeedsLayout]; }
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
    [o appendString:@"\nsymbols:\n"];
    for (NSString *base in @[@"SBHIconGridSizeClass", @"SBIconGridSizeClass"]) {
        for (NSString *suf in @[@"Default", @"Small", @"Medium", @"Large", @"ExtraLarge", @"NewsLargeTall", @"Invalid", @"Sizes"]) {
            NSString *name = [base stringByAppendingString:suf];
            if (dlsym(RTLD_DEFAULT, name.UTF8String)) [o appendFormat:@"  %@ exists\n", name];
        }
    }
    WriteText(o, @"debug.txt");
}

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
    [self showValue];
    return self;
}
- (void)showValue { self.value.text = [NSString stringWithFormat:@"%.2f", self.slider.value]; }
- (void)slide { gIconScale = self.slider.value; [self showValue]; RefreshAll(); }
- (void)switchNames { gHideApp = gHideWidget = gHideFolder = self.names.on; RefreshAll(); }
- (void)apply {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kSuite];
    [d setDouble:gIconScale forKey:@"iconScale"];
    [d setBool:gHideApp forKey:@"hideAppLabels"];
    [d setBool:gHideWidget forKey:@"hideWidgetLabels"];
    [d setBool:gHideFolder forKey:@"hideFolderLabels"];
    [d synchronize];
    Diag([NSString stringWithFormat:@"PANEL apply scale=%.2f", gIconScale]);
    [self setCollapsed:YES];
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

static void ShowPanel(UIViewController *vc, BOOL show) {
    BOOL wasShown = gPanel != nil;
    [gPanel removeFromSuperview];
    gPanel = nil;
    if (!show) {
        if (wasShown) { LoadPrefs(); RefreshAll(); }   // drop changes that were not applied
        return;
    }
    UIWindow *win = vc.view.window;
    if (!gQuickPanel || !win) return;
    gPanel = [[COIPanel alloc] initWithFrame:CGRectMake(10, 0, win.bounds.size.width - 20, 172)];
    [win addSubview:gPanel];
    [gPanel setCollapsed:YES];
}

#pragma mark - size probe (works on a detached copy of a page, the real layout is not touched)

static void SizeProbe(void) {
    STEP("sizeProbe");
    NSMutableString *o = [NSMutableString stringWithFormat:@"size probe %s\n", COI_VERSION];
    @try {
        Class lvc = NSClassFromString(@"SBIconListView"), mc = NSClassFromString(@"SBIconListModel");
        NSMutableArray *lists = [NSMutableArray array];
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)sc).windows) if (lvc) Walk(w, lvc, lists);
        }
        SBIconListModel *real = nil;
        BOOL realHasWidget = NO;
        for (UIView *lv in lists) {
            if (![NSStringFromClass([lv class]) isEqualToString:@"SBIconListView"]) continue;
            SBIconListModel *m = Obj(lv, @"model");
            BOOL widget = NO;
            for (id i in [m icons]) if ([i isKindOfClass:NSClassFromString(@"SBWidgetIcon")]) widget = YES;
            if ([m icons].count && (!real || (widget && !realHasWidget))) { real = m; realHasWidget = widget; }
        }
        if (!real || !mc) [o appendString:@"no page found\n"];
        else {
            NSArray *icons = [[real icons] copy];
            SBIcon *test = nil;
            for (id i in icons) if ([i isKindOfClass:NSClassFromString(@"SBApplicationIcon")]) { test = i; break; }
            SBHIconGridSizeClassSizes sizes = [real iconGridSizeClassSizes];
            sizes.s[3] = (SBHIconGridSize){2, 1};   // class 4
            sizes.s[4] = (SBHIconGridSize){1, 2};   // class 5
            NSUInteger classes[3] = {1, 4, 5};
            for (int t = 0; test && t < 3; t++) {
                NSUInteger before = [test gridSizeClass];
                gProbing = YES;
                @try {
                    SBIconListModel *copy = [[mc alloc] initWithFolder:nil gridSize:[real gridSize] gridSizeClassSizes:sizes];
                    [copy setAllowedGridSizeClasses:63];
                    NSUInteger added = 0;
                    for (id i in icons) added += [copy addIcon:i gridCellInfoOptions:0 mutationOptions:0];
                    NSMutableArray *pos = [NSMutableArray array];
                    for (id i in icons) [pos addObject:@([copy gridCellIndexForIcon:i gridCellInfoOptions:0])];
                    id res = [copy changeGridSizeClassOfContainedIcon:test toGridSizeClass:classes[t] gridCellInfoOptions:0];
                    [o appendFormat:@"\nclass %lu: added %lu/%lu result=%@ testClass=%lu\n", (unsigned long)classes[t],
                        (unsigned long)added, (unsigned long)icons.count, res ? NSStringFromClass([res class]) : @"nil",
                        (unsigned long)[test gridSizeClass]];
                    for (NSUInteger k = 0; k < icons.count; k++) {
                        id i = icons[k];
                        [o appendFormat:@"  %@%@ class=%@ cell %@ -> %lu\n", i == test ? @"TEST " : @"",
                            StringFrom(i, @"applicationBundleID") ?: StringFrom(i, @"displayName"), Get(i, @"gridSizeClass"),
                            pos[k], (unsigned long)[copy gridCellIndexForIcon:i gridCellInfoOptions:0]];
                    }
                } @catch (NSException *e) {
                    [o appendFormat:@"\nclass %lu exception %@: %@\n", (unsigned long)classes[t], e.name, e.reason];
                } @finally {
                    [test setGridSizeClass:before];
                    gProbing = NO;
                }
            }
        }
    } @catch (NSException *e) {
        [o appendFormat:@"probe exception %@: %@\n", e.name, e.reason];
    }
    WriteText(o, @"sizeprobe.txt");
}

%group ProbeSupport
%hook SBApplicationIcon
- (NSUInteger)supportedGridSizeClasses { return gProbing ? 63 : %orig; }
%end
%end

static void BuildReport(void) {
    dispatch_sync(gDiagQ, ^{ DiagFlushLocked(); });
    NSMutableString *o = [NSMutableString stringWithFormat:@"##### ColorOSIcons report %s #####\n%@\niOS %@\n",
        COI_VERSION, [NSDate date], [UIDevice currentDevice].systemVersion];
    [o appendFormat:@"enabled=%d iconScale=%.2f hideBadges=%d hideLabels app=%d widget=%d folder=%d panel=%d guardTripped=%d\n",
        gEnabled, gIconScale, gHideBadges, gHideApp, gHideWidget, gHideFolder, gQuickPanel, gGuardTripped];
    [o appendFormat:@"badgesHidden=%lu widgetScale=%lu\n", (unsigned long)gBadgeKills, (unsigned long)gWidgetScaled];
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
    [[NSFileManager defaultManager] removeItemAtPath:Path(@".starting") error:nil];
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
        LoadPrefs();
        StartGuard();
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
        notify_register_dispatch("com.coloros.icons/probe", &token, dispatch_get_main_queue(), ^(int t) {
            Diag(@"SIZE PROBE requested");
            if (gEnabled && !gGuardTripped) SizeProbe();
            Probe();
            Snapshot(@"manual");
            BuildReport();
        });
        notify_register_dispatch("com.apple.springboard.lockstate", &token, dispatch_get_main_queue(), ^(int t) {
            uint64_t st = 0;
            notify_get_state(t, &st);
            Diag([NSString stringWithFormat:@"LOCKSTATE %llu", st]);
            if (st == 0) SnapshotLater(@"unlock", 1.5);
        });
        SnapshotLater(@"start", 12.0);

        if (!gEnabled) return;

        Class app = NSClassFromString(@"SBApplicationIcon");
        Class icon = NSClassFromString(@"SBIcon"), folder = NSClassFromString(@"SBFolderIcon");
        if (NSClassFromString(@"SBIconImageView") && NSClassFromString(@"SBIconView")) { %init(Size); }
        if (gHideBadges) {
            if (NSClassFromString(@"SBIconBadgeView")) { %init(BadgeView); }
            if (Has(icon, @"badgeNumberOrString")) { %init(BadgeIcon); }
            if (Has(app, @"badgeNumberOrString")) { %init(BadgeApp); }
            if (Has(folder, @"badgeNumberOrString")) { %init(BadgeFolder); }
        }
        if (Has(app, @"supportedGridSizeClasses")) { %init(ProbeSupport); }
        if (Has(NSClassFromString(@"SBRootFolderController"), @"setEditing:animated:")) { %init(Editing); }
    }
}
