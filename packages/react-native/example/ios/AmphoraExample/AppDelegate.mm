#import "AppDelegate.h"

#import <AmphoraReactNative/AmphoraHost.h>
#import <React/RCTBundleURLProvider.h>
#import <React/RCTDevLoadingViewSetEnabled.h>

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
  // First: iOS may have started the app only to say what became of its uploads.
  [AmphoraHost start];

  self.moduleName = @"AmphoraExample";
  // For e2e/ios.sh, which names a file and a server to try them with, or a screen to show.
  NSUserDefaults *arguments = NSUserDefaults.standardUserDefaults;
  self.initialProps = [arguments dictionaryWithValuesForKeys:@[ @"source", @"endpoint", @"demo" ]];
  // It lies across the status bar in every picture otherwise.
  if (self.initialProps[@"demo"] != NSNull.null) RCTDevLoadingViewSetEnabled(NO);

  return [super application:application didFinishLaunchingWithOptions:launchOptions];
}

- (void)application:(UIApplication *)application
    handleEventsForBackgroundURLSession:(NSString *)identifier
                      completionHandler:(void (^)(void))completionHandler
{
  [AmphoraHost handleBackgroundEventsWithIdentifier:identifier completionHandler:completionHandler];
}

- (NSURL *)sourceURLForBridge:(RCTBridge *)bridge
{
  return [self bundleURL];
}

- (NSURL *)bundleURL
{
#if DEBUG
  return [[RCTBundleURLProvider sharedSettings] jsBundleURLForBundleRoot:@"index"];
#else
  return [[NSBundle mainBundle] URLForResource:@"main" withExtension:@"jsbundle"];
#endif
}

@end
