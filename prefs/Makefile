include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = ColorOSIconsPrefs

ColorOSIconsPrefs_FILES = RootListController.m
ColorOSIconsPrefs_FRAMEWORKS = UIKit
ColorOSIconsPrefs_PRIVATE_FRAMEWORKS = Preferences
ColorOSIconsPrefs_INSTALL_PATH = /Library/PreferenceBundles
ColorOSIconsPrefs_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/bundle.mk

internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp entry.plist $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/ColorOSIconsPrefs.plist$(ECHO_END)
