// Triggers HopcastEarlyBuild (HopcastEarlyBuild.swift) on every launch, background
// relaunches by CoreBluetooth state restoration included, whatever the host app template
// (classic AppDelegate, UIScene, implicit Flutter engine). UIApplicationDidFinishLaunching-
// Notification is posted synchronously at the end of launch, before the main run loop
// delivers any other event. The Swift class is looked up by its Objective-C runtime name
// so that this file needs no generated Swift header.
#import <UIKit/UIKit.h>

@interface HopcastEarlyLoad : NSObject
@end

@implementation HopcastEarlyLoad

+ (void)load {
  [[NSNotificationCenter defaultCenter]
      addObserverForName:UIApplicationDidFinishLaunchingNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                Class cls = NSClassFromString(@"HopcastEarlyBuild");
                SEL sel = NSSelectorFromString(@"runIfNeeded");
                if (cls != Nil && [cls respondsToSelector:sel]) {
                  ((void (*)(id, SEL))[cls methodForSelector:sel])(cls, sel);
                }
              }];
}

@end
