// Declarations for the private Xcode interfaces the app calls: CoreSimulator for the list and the
// picture, SimulatorKit for input. Written from the type information in the installed frameworks
// (Xcode 27.2). Apple documents none of this, so each new Xcode has to be tested again.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>

NS_ASSUME_NONNULL_BEGIN

@protocol HKRuntime <NSObject>
- (nullable NSString *)name;
@end

@protocol HKDevice <NSObject>
- (NSUUID *)UDID;
- (NSString *)name;
- (unsigned long long)state; // 0 creating, 1 shut down, 2 starting, 3 running, 4 shutting down
- (nullable id<HKRuntime>)runtime;
- (id)io;
- (mach_port_t)lookup:(NSString *)service error:(NSError **)error __attribute__((swift_error(none)));
@end

@protocol HKScreenProperties
- (unsigned int)screenID;
- (unsigned int)uiOrientation;
@end

@protocol HKScreen
- (void)registerScreenCallbacksWithUUID:(NSUUID *)uuid
                          callbackQueue:(dispatch_queue_t)queue
                          frameCallback:(void (^)(void))frame
                surfacesChangedCallback:(void (^)(IOSurface *_Nullable, IOSurface *_Nullable))surfaces
              propertiesChangedCallback:(void (^)(id<HKScreenProperties> _Nullable))properties;
- (void)unregisterScreenCallbacksWithUUID:(NSUUID *)uuid;
- (id<HKScreenProperties>)screenProperties;
@end

@protocol HKInputClient
- (void)sendWithMessage:(void *)message
           freeWhenDone:(BOOL)free
        completionQueue:(nullable dispatch_queue_t)queue
             completion:(nullable void (^)(NSError *_Nullable))completion;
@end

/// Loads both frameworks from the Xcode at `developerDir`. Safe to call again.
BOOL HKLoad(NSString *developerDir, NSError **error);
/// Calls `each` for every simulator in the usual set. One at a time, because Swift refuses an array
/// of objects that don't declare the protocol, and Xcode's don't.
BOOL HKEachDevice(NSString *developerDir, NSError **error, void (NS_NOESCAPE ^each)(id<HKDevice> device));
/// The main screen of a running simulator. Waits up to 5 seconds, so call it off the main thread.
id<HKScreen> _Nullable HKMainScreen(id<HKDevice> device);
id<HKInputClient> _Nullable HKMakeInputClient(id<HKDevice> device, NSError **error);

// Messages for HKInputClient. NULL when SimulatorKit has no such function, or drops the event:
// it ignores moves that come less than about 16 ms apart.
/// `eventType` is an NSEventType: 1 down, 2 up, 6 dragged. x and y run 0...1.
void *_Nullable HKTouchMessage(double x, double y, uint64_t eventType);
void *_Nullable HKKeyMessage(uint32_t usage, BOOL down);
void *_Nullable HKHomeMessage(BOOL down);

/// Turns the simulated device. `orientation` is a UIDeviceOrientation.
BOOL HKRotate(id<HKDevice> device, uint32_t orientation, NSError **error);

/// Tells Core Animation that the same IOSurface has new pixels.
void HKContentsChanged(CALayer *layer);

NS_ASSUME_NONNULL_END
