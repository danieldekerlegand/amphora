#import "AppDelegate.h"

#import <AmphoraReactNative/AmphoraHost.h>
#import <React/RCTBridgeModule.h>
#import <React/RCTBundleURLProvider.h>
#import <React/RCTDevLoadingViewSetEnabled.h>

#import <sys/utsname.h>

/// `pickFile` in src/pick.ts keeps each file in a folder of its own, Documents/<UUID>/. This is the other end of it.
@interface KeptFiles : NSObject <RCTBridgeModule>
@end

@implementation KeptFiles

RCT_EXPORT_MODULE()

RCT_EXPORT_METHOD(remove : (NSString *)uri resolve : (RCTPromiseResolveBlock)resolve reject : (RCTPromiseRejectBlock)reject)
{
  NSString *folder = [NSURL URLWithString:uri].URLByDeletingLastPathComponent.lastPathComponent;
  if ([[NSUUID alloc] initWithUUIDString:folder ?: @""] == nil) return resolve(nil); // not one of those
  NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
  NSError *error;
  if ([NSFileManager.defaultManager removeItemAtURL:[documents URLByAppendingPathComponent:folder] error:&error]) return resolve(nil);
  reject(@"E_FILE", error.localizedDescription, error);
}

@end

/// For the evidence that src/report.ts writes down.
static NSDictionary *device(void)
{
  struct utsname machine;
  uname(&machine);
  NSDictionary *app = NSBundle.mainBundle.infoDictionary;
  return @{
    @"model" : @(machine.machine),
    @"system" : [NSString stringWithFormat:@"%@ %@", UIDevice.currentDevice.systemName, UIDevice.currentDevice.systemVersion],
    @"build" : NSProcessInfo.processInfo.operatingSystemVersionString,
    @"app" : [NSString stringWithFormat:@"%@ (%@)", app[@"CFBundleShortVersionString"], app[@"CFBundleVersion"]],
  };
}

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
  // First: iOS may have started the app only to say what became of its uploads.
  [AmphoraHost start];

  self.moduleName = @"AmphoraExample";
  // For e2e/ios.sh, which names a file and a server to try them with, or a screen to show.
  NSUserDefaults *arguments = NSUserDefaults.standardUserDefaults;
  NSMutableDictionary *props = [[arguments dictionaryWithValuesForKeys:@[ @"source", @"endpoint", @"demo" ]] mutableCopy];
  props[@"device"] = device();
  self.initialProps = props;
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
