#import "AppDelegate.h"

#import <AmphoraReactNative/AmphoraHost.h>
#import <React/RCTBridgeModule.h>
#import <React/RCTBundleURLProvider.h>
#import <React/RCTDevLoadingViewSetEnabled.h>
#import <React/RCTUtils.h>

#import <sys/utsname.h>

/// `pickFile` in src/pick.ts keeps each file in a folder of its own, Documents/<UUID>/. This is the other end of it.
@interface KeptFiles : NSObject <RCTBridgeModule>
@end

@implementation KeptFiles

RCT_EXPORT_MODULE()

static NSURL *documents(void)
{
  return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
}

/// The name of the file's folder, or nil if `pickFile` did not make it.
static NSString *folderOf(NSString *uri)
{
  NSString *folder = [NSURL URLWithString:uri].URLByDeletingLastPathComponent.lastPathComponent;
  return [[NSUUID alloc] initWithUUIDString:folder ?: @""] == nil ? nil : folder;
}

RCT_EXPORT_METHOD(remove : (NSString *)uri resolve : (RCTPromiseResolveBlock)resolve reject : (RCTPromiseRejectBlock)reject)
{
  NSString *folder = folderOf(uri);
  NSError *error;
  if (folder == nil || [NSFileManager.defaultManager removeItemAtURL:[documents() URLByAppendingPathComponent:folder] error:&error]) {
    return resolve(nil);
  }
  reject(@"E_FILE", error.localizedDescription, error);
}

/// Resolves once the picker has left the screen. A sheet that is presented before that never shows.
RCT_EXPORT_METHOD(whenClear : (RCTPromiseResolveBlock)resolve reject : (RCTPromiseRejectBlock)reject)
{
  dispatch_async(dispatch_get_main_queue(), ^{ [self waitUntilClear:60 then:resolve]; });
}

- (void)waitUntilClear:(int)tries then:(RCTPromiseResolveBlock)resolve
{
  if (tries == 0 || RCTKeyWindow().rootViewController.presentedViewController == nil) return resolve(nil);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [self waitUntilClear:tries - 1 then:resolve];
  });
}

/// Deletes the others, of those made before `launchedAt`, which is in milliseconds.
RCT_EXPORT_METHOD(keepOnly : (NSArray<NSString *> *)uris launchedAt : (double)launchedAt resolve
                  : (RCTPromiseResolveBlock)resolve reject : (RCTPromiseRejectBlock)reject)
{
  NSMutableSet<NSString *> *wanted = [NSMutableSet new];
  for (NSString *uri in uris) {
    NSString *folder = folderOf(uri);
    if (folder != nil) [wanted addObject:folder];
  }
  NSArray<NSURL *> *found = [NSFileManager.defaultManager contentsOfDirectoryAtURL:documents()
                                                        includingPropertiesForKeys:@[ NSURLCreationDateKey ]
                                                                           options:0
                                                                             error:nil];
  for (NSURL *folder in found) {
    NSString *name = folder.lastPathComponent;
    NSDate *made;
    [folder getResourceValue:&made forKey:NSURLCreationDateKey error:nil];
    if ([wanted containsObject:name] || [[NSUUID alloc] initWithUUIDString:name] == nil) continue;
    if (made == nil || made.timeIntervalSince1970 * 1000 >= launchedAt) continue;
    [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
  }
  resolve(nil);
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
  // "Connect to Metro" lies across the status bar in every picture otherwise.
  RCTDevLoadingViewSetEnabled(NO);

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
