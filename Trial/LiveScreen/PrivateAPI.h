// Declarations for the private Xcode interfaces this trial calls.
// Written from the Objective-C type information in the installed frameworks
// (Xcode 27.2). None of this is documented by Apple and any Xcode can change it.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <mach/mach.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

// CoreSimulator
@protocol HKDevice <NSObject>
@property (readonly) NSUUID *UDID;
@property (readonly) NSString *name;
@property (readonly) unsigned long long state; // 1 shut down, 3 booted
@property (readonly) id io;
- (mach_port_t)lookup:(NSString *)service error:(NSError **)error __attribute__((swift_error(none)));
@end

@interface SimDeviceSet : NSObject
@property (readonly) NSArray<id<HKDevice>> *devices;
@end

@interface SimServiceContext : NSObject
+ (nullable instancetype)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)error;
- (nullable SimDeviceSet *)defaultDeviceSetWithError:(NSError **)error;
@end

@protocol HKDeviceIO
- (NSArray *)ioPorts;
@end
@protocol HKPort
- (id)descriptor;
@end

@protocol HKScreenProperties
- (unsigned int)screenID;
- (unsigned int)uiOrientation;
- (CGSize)pixelSize;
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

@protocol HKScreenAdapter
- (void)enumerateScreensWithCompletionQueue:(dispatch_queue_t)queue
                          completionHandler:(void (^)(NSArray *_Nullable, NSError *_Nullable))handler;
@end

// SimulatorKit
@protocol HKInputClient
- (nullable instancetype)initWithDevice:(id<HKDevice>)device error:(NSError **)error;
- (void)sendWithMessage:(void *)message
           freeWhenDone:(BOOL)free
        completionQueue:(nullable dispatch_queue_t)queue
             completion:(nullable void (^)(NSError *_Nullable))completion;
@end

typedef void *_Nullable (*HKTouchMessage)(CGPoint *first, CGPoint *_Nullable second, uint32_t target,
                                          uint64_t eventType, CGSize size, uint64_t edge);
typedef void *_Nullable (*HKButtonMessage)(uint32_t button, uint32_t direction, uint32_t target);
typedef void *_Nullable (*HKKeyMessage)(uint32_t usage, uint32_t direction);

static inline id<HKInputClient> _Nullable HKMakeInputClient(id<HKDevice> device, NSError **error) {
    Class type = NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient");
    return [(id<HKInputClient>)[type alloc] initWithDevice:device error:error];
}

// Looked up by name, so the app needs no link-time dependency on the private frameworks.
static inline NSArray<id<HKDevice>> *_Nullable HKDevices(NSString *developerDir, NSError **error) {
    id context = [(id)NSClassFromString(@"SimServiceContext") sharedServiceContextForDeveloperDir:developerDir error:error];
    return [[context defaultDeviceSetWithError:error] devices];
}

@interface CALayer (HKTrial)
- (void)setContentsChanged; // tells Core Animation the same IOSurface has new pixels
@end

NS_ASSUME_NONNULL_END
