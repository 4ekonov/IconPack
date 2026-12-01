#import <Preferences/PSSpecifier.h>
#import <notify.h>
#import "RootListController.h"

@implementation ColorOSIconsRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

// "Apply (respring)" button: tells the tweak (running in SpringBoard) to relaunch SpringBoard.
- (void)applyAndRespring {
    notify_post("com.coloros.icons/reload");
    notify_post("com.coloros.icons/respring");
}

- (id)guardStatus:(PSSpecifier *)spec {
    BOOL off = [[NSFileManager defaultManager] fileExistsAtPath:@"/var/mobile/Library/ColorOSIcons/.disabled"];
    return off ? @"отключены (был вылет)" : @"включены";
}

- (id)reportStatus:(PSSpecifier *)spec {
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:@"/var/mobile/Library/ColorOSIcons/report.txt" error:nil];
    if (!a) return @"ещё не собран";
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss";
    return [NSString stringWithFormat:@"%@, %llu КБ", [df stringFromDate:a.fileModificationDate], a.fileSize / 1024];
}

// "Collect report": SpringBoard writes snapshots + logs into one file, we show when it is ready.
- (void)makeReport {
    notify_post("com.coloros.icons/report");
    __weak typeof(self) ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [ws reloadSpecifiers]; });
}

- (void)resetGuard {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:@"/var/mobile/Library/ColorOSIcons/.disabled" error:nil];
    [fm removeItemAtPath:@"/var/mobile/Library/ColorOSIcons/.starting" error:nil];
    [self reloadSpecifiers];
}

@end
