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

- (void)resetGuard {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:@"/var/mobile/Library/ColorOSIcons/.disabled" error:nil];
    [fm removeItemAtPath:@"/var/mobile/Library/ColorOSIcons/.starting" error:nil];
    [self reloadSpecifiers];
}

@end
