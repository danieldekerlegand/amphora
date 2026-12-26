#import "AmphoraHost.h"

#import <React/RCTBridgeModule.h>
#import <React/RCTEventEmitter.h>

#if __has_include(<AmphoraReactNative/AmphoraReactNative-Swift.h>)
#import <AmphoraReactNative/AmphoraReactNative-Swift.h>
#else
#import "AmphoraReactNative-Swift.h"
#endif

@implementation AmphoraHost

+ (void)start
{
  [AmphoraReactNative start];
}

+ (void)handleBackgroundEventsWithIdentifier:(NSString *)identifier completionHandler:(void (^)(void))completionHandler
{
  [AmphoraReactNative handleBackgroundEventsWithIdentifier:identifier completionHandler:completionHandler];
}

@end

#ifdef RCT_NEW_ARCH_ENABLED
#import <AmphoraSpec/AmphoraSpec.h>
@interface AmphoraModule : RCTEventEmitter <NativeAmphoraSpec>
#else
@interface AmphoraModule : RCTEventEmitter <RCTBridgeModule>
#endif
@end

/// Commands in, events out. Uploads go on in the background session whether or not this object, or any
/// JavaScript, exists. `AmphoraReactNative.swift` does the work.
@implementation AmphoraModule {
  id _subscription;
}

RCT_EXPORT_MODULE(Amphora)

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

- (NSArray<NSString *> *)supportedEvents
{
  return @[ @"amphora" ];
}

- (void)startObserving
{
  __weak AmphoraModule *weakSelf = self;
  _subscription = [AmphoraReactNative subscribe:^(NSDictionary<NSString *, id> *event) {
    [weakSelf sendEventWithName:@"amphora" body:event];
  }];
}

- (void)stopObserving
{
  [AmphoraReactNative unsubscribe:_subscription];
  _subscription = nil;
}

/// JavaScript was reloaded, or the app's React surface is gone. The uploads are not.
- (void)invalidate
{
  [self stopObserving];
  [super invalidate];
}

RCT_EXPORT_METHOD(ready : (RCTPromiseResolveBlock)resolve reject : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative readyWithResolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(enqueue
                  : (NSDictionary *)request resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative enqueue:request resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(pause
                  : (NSString *)id resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative pause:id resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(resume
                  : (NSString *)id resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative resume:id resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(cancel
                  : (NSString *)id resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative cancel:id resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(retry
                  : (NSString *)id resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative retry:id resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(allowMobileData
                  : (NSString *)id resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative allowMobileData:id resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(remove
                  : (NSString *)id resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative remove:id resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(getJob
                  : (NSString *)id resolve
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative job:id resolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(getJobs : (RCTPromiseResolveBlock)resolve reject : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative jobsWithResolve:resolve reject:reject];
}

RCT_EXPORT_METHOD(getConditions
                  : (RCTPromiseResolveBlock)resolve reject
                  : (RCTPromiseRejectBlock)reject)
{
  [AmphoraReactNative conditionsWithResolve:resolve reject:reject];
}

#ifdef RCT_NEW_ARCH_ENABLED
- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeAmphoraSpecJSI>(params);
}
#endif

@end
