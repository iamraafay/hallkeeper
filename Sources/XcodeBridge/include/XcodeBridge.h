// Declarations for the private Xcode interfaces the app calls: CoreSimulator for the list and the
// picture, and the simulator's own input service. Written from the type information in the installed
// frameworks (Xcode 27.2). Apple documents none of this, so each new Xcode has to be tested again.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <xpc/xpc.h>

NS_ASSUME_NONNULL_BEGIN

@protocol HKRuntime <NSObject>
- (nullable NSString *)name;
@end

@protocol HKDeviceType <NSObject>
- (nullable NSDictionary *)capabilities;
@end

@protocol HKDevice <NSObject>
- (NSUUID *)UDID;
- (NSString *)name;
- (unsigned long long)state; // 0 creating, 1 shut down, 2 starting, 3 running, 4 shutting down
- (nullable id<HKRuntime>)runtime;
- (nullable id<HKDeviceType>)deviceType;
- (id)io;
- (BOOL)darwinNotificationGetState:(uint64_t *)state name:(NSString *)name error:(NSError **)error __attribute__((swift_error(none)));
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

/// Calls `each` for every simulator in the usual set. One at a time, because Swift refuses an array
/// of objects that don't declare the protocol, and Xcode's don't.
BOOL HKEachDevice(NSString *developerDir, NSError **error, void (NS_NOESCAPE ^each)(id<HKDevice> device));
/// The main screen of a running simulator. Waits up to 5 seconds, so call it off the main thread.
id<HKScreen> _Nullable HKMainScreen(id<HKDevice> device);
/// The service in a running simulator that takes touches, keys and buttons.
extern const char *const HKInputService;
/// A connection to that service, not resumed yet. Can wait on CoreSimulator, so call it off the main thread.
xpc_connection_t _Nullable HKConnectInput(id<HKDevice> device, NSError **error);

/// How the simulated device itself stands, as a UIDeviceOrientation, also while an app stays upright.
/// 0 when it doesn't say, as before its first turn. Can wait on CoreSimulator, so call it off the main thread.
uint32_t HKStanding(id<HKDevice> device);
/// Turns the simulated device. `orientation` is a UIDeviceOrientation.
BOOL HKRotate(id<HKDevice> device, uint32_t orientation, NSError **error);

/// Tells Core Animation that the same IOSurface has new pixels.
void HKContentsChanged(CALayer *layer);

NS_ASSUME_NONNULL_END
