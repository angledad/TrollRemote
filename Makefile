TARGET := iphone:clang:latest:14.0
ARCHS := arm64

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = TrollRemote

TrollRemote_FILES = Sources/main.m Sources/AppDelegate.m Sources/RootViewController.m Sources/HIDBridge.m Sources/KeepAliveManager.m
TrollRemote_FRAMEWORKS = UIKit Foundation AVFoundation CoreGraphics GameController CoreBluetooth
TrollRemote_CFLAGS = -fobjc-arc -Wno-error -Wno-deprecated-declarations -Wno-unused-const-variable
TrollRemote_CODESIGN_FLAGS = -STrollRemote.entitlements

include $(THEOS_MAKE_PATH)/application.mk
