# @amphora/react-native

> **Status:** Draft · **Updated:** 2026-12-26 · **Owner:** Daniel DeKerlegand

Commands in, events out. The uploads themselves run natively, and go on while the app is suspended or gone,
when no JavaScript runs.

```ts
import { addListener, enqueue, restoreUploads } from '@amphora/react-native';

const { report, jobs } = await restoreUploads(); // first: what survived since the app last ran
const stop = addListener((event) => {
  if (event.type === 'progress') show(event.id, event.bytesTransferred / event.sizeBytes);
  if (event.type === 'stateChanged') update(event.job);
});
const id = await enqueue({ sourceUri, endpoint: 'https://example.com/files/', contentType: 'video/mp4' });
```

`src/types.ts` has the whole surface. `pause`, `resume`, `cancel`, `retry`, `allowMobileData` and `remove` take an id, and work on a job this
run of the app has never seen. A request that is malformed is refused with the code `E_REQUEST`, anything else
that goes wrong with `E_AMPHORA`. Events that happen while JavaScript is not running are not replayed; call
`getJobs()` when it is back.

## Installing

Nothing is published yet, so a host takes the package and both native libraries from a checkout of this
repository. [`example/`](example) is such a host. React Native 0.76 to 0.79; iOS 15.1, Android 8 (API 26). From 0.80 on the template's Kotlin is
2.1, which the Room 2.6.1 that Amphora is built with cannot read.

```sh
echo 'install-links=true' >> .npmrc
npm install path/to/amphora/packages/react-native
```

The first line makes npm copy the package. Without it npm makes a link, which Metro does not follow; the example
lives with that, and its [`metro.config.js`](example/metro.config.js) shows how. npm does not notice when the checkout
changes: after a pull, `npm uninstall @amphora/react-native` and install it again, or the old bindings meet the new
native libraries.

**Android.** Autolinking finds the module. Amphora itself goes in `settings.gradle`:

```groovy
include ':amphora'
project(':amphora').projectDir = file('path/to/amphora/android')
```

and its Room plugin in the root `build.gradle`: `classpath("androidx.room:room-gradle-plugin:2.6.1")`.
There too, set `minSdkVersion = 26`: the template says 24, and the build is refused with it.

To send an `Authorization` header, set it in `Application.onCreate`, because uploads also run in processes that
never start React Native: `AmphoraUploader.setTokenProvider { yourToken() }`.

**iOS.** Add `pod 'Amphora', :path => 'path/to/amphora/ios'` to the Podfile, and two calls to the app delegate:

```objc
#import <AmphoraReactNative/AmphoraHost.h>

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
  [AmphoraHost start]; // first: iOS may have started the app only to say what became of its uploads
  …
}

- (void)application:(UIApplication *)application
    handleEventsForBackgroundURLSession:(NSString *)identifier
                      completionHandler:(void (^)(void))completionHandler
{
  [AmphoraHost handleBackgroundEventsWithIdentifier:identifier completionHandler:completionHandler];
}
```

From Swift, `AmphoraReactNative.start(tokenProvider:)` also takes the `Authorization` header. What the server
needs is in the [iOS guide](../../docs/guides/ios-host-integration.md#what-your-server-needs).

## What is tested

CI builds the example for both platforms and runs [`example/src/e2e.ts`](example/src/e2e.ts) in it, on an emulator
and a simulator, against a real tusd: every method, every event, every field of a job, and the bytes at rest compared with
the source. Not on a device, and not across a suspension.
