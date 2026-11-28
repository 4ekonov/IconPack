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

@end
