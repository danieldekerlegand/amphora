#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// For an app delegate in Objective-C, which cannot see the Swift half of a static pod. In Swift, use
/// `AmphoraReactNative`, which also takes a token provider.
@interface AmphoraHost : NSObject

/// Call first thing in `application:didFinishLaunchingWithOptions:`.
+ (void)start;

/// Call from `application:handleEventsForBackgroundURLSession:completionHandler:`.
+ (void)handleBackgroundEventsWithIdentifier:(NSString *)identifier completionHandler:(void (^)(void))completionHandler;

@end

NS_ASSUME_NONNULL_END
