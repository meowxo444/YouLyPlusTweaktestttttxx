export ARCHS = arm64 arm64e
export TARGET = iphone:clang:16.5:15.0

INSTALL_TARGET_PROCESSES = TIDAL

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = YouLyPlusTidal

YouLyPlusTidal_FILES = Tweak.xm
YouLyPlusTidal_CFLAGS = -fobjc-arc -Wno-deprecated-declaration -Wno-unused-variable
YouLyPlusTidal_FRAMEWORKS = UIKit Foundation CoreFoundation MediaPlayer CoreMedia AVFoundation CoreGraphics QuartzCore
YouLyPlusTidal_LIBRARIES = objc

include $(THEOS_MAKE_PATH)/tweak.mk
