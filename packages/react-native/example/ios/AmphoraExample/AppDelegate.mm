#import "AppDelegate.h"

#import <AmphoraReactNative/AmphoraReactNative-Swift.h>
#import <React/RCTBundleURLProvider.h>

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
  // First: iOS may have started the app only to say what became of its uploads.
  [AmphoraReactNative start];

  self.moduleName = @"AmphoraExample";
  // For e2e/ios.sh, which names a file and a server to try them with.
  NSUserDefaults *arguments = NSUserDefaults.standardUserDefaults;
  self.initialProps = [arguments dictionaryWithValuesForKeys:@[ @"source", @"endpoint" ]];

  return [super application:application didFinishLaunchingWithOptions:launchOptions];
}

- (void)application:(UIApplication *)application
    handleEventsForBackgroundURLSession:(NSString *)identifier
                      completionHandler:(void (^)(void))completionHandler
{
  [AmphoraReactNative handleBackgroundEventsWithIdentifier:identifier completionHandler:completionHandler];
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
