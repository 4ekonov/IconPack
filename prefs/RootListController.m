#import "RootListController.h"
#import <UIKit/UIKit.h>
#import <notify.h>

static NSString *const kDir = @"/var/mobile/Library/ColorOSIcons";
static NSString *const kReport = @"/var/mobile/Media/Downloads/ColorOSIcons-report.txt";

@implementation ColorOSIconsRootListController

- (NSArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    return _specifiers;
}

- (id)guardStatus:(PSSpecifier *)spec {
    BOOL off = [[NSFileManager defaultManager] fileExistsAtPath:[kDir stringByAppendingPathComponent:@".disabled"]];
    return off ? @"Сработала" : @"Не срабатывала";
}

- (id)reportStatus:(PSSpecifier *)spec {
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:kReport error:nil];
    if (!a) return @"Ещё не собран";
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"dd.MM HH:mm:ss";
    return [f stringFromDate:a.fileModificationDate];
}

- (void)resetGuard {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:[kDir stringByAppendingPathComponent:@".disabled"] error:nil];
    [fm removeItemAtPath:[kDir stringByAppendingPathComponent:@".starting"] error:nil];
    [self reloadSpecifiers];
}

- (void)makeReport {
    notify_post("com.coloros.icons/report");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self reloadSpecifiers];
    });
}

- (void)sizeProbe {
    notify_post("com.coloros.icons/probe");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self reloadSpecifiers];
    });
}

- (void)applyAndRespring {
    [self.view endEditing:YES];
    notify_post("com.coloros.icons/respring");
}

@end
