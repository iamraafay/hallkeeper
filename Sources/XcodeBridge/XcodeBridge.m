#import "XcodeBridge.h"
#import <dlfcn.h>

@protocol HKContextType
+ (nullable id)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)error;
- (nullable id)defaultDeviceSetWithError:(NSError **)error;
- (NSArray *)devices;
@end
@protocol HKPorts
- (NSArray *)ioPorts;
- (id)descriptor;
- (void)enumerateScreensWithCompletionQueue:(dispatch_queue_t)queue
                          completionHandler:(void (^)(NSArray *_Nullable, NSError *_Nullable))handler;
@end
@protocol HKInputClientMaking
- (nullable instancetype)initWithDevice:(id)device error:(NSError **)error;
@end
@protocol HKLayer
- (void)setContentsChanged;
@end

typedef void *(*TouchFunction)(CGPoint *, CGPoint *, uint32_t, uint64_t, CGSize, uint64_t);
typedef void *(*ButtonFunction)(uint32_t, uint32_t, uint32_t);
typedef void *(*KeyFunction)(uint32_t, uint32_t);

static TouchFunction touchFunction;
static ButtonFunction buttonFunction;
static KeyFunction keyFunction;

// With Xcode 27.2 and iOS 27.2, touch, Home and keys all have to go to the main screen's target.
// The targets used with older versions (0x33 for Home, 100 for keys) are silently ignored.
static const uint32_t mainScreen = 0x32;

static NSError *problem(NSString *text) {
    return [NSError errorWithDomain:@"Hallkeeper" code:1 userInfo:@{NSLocalizedDescriptionKey: text}];
}

BOOL HKLoad(NSString *developerDir, NSError **error) {
    static BOOL loaded = NO;
    @synchronized([NSProcessInfo processInfo]) {
        if (loaded) return YES;
        NSString *kitPath = [[developerDir stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@"SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
        void *core = dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW);
        void *kit = core ? dlopen(kitPath.fileSystemRepresentation, RTLD_NOW) : NULL;
        if (!kit) {
            if (error) *error = problem(@"Xcode’s simulators couldn’t be reached. Check that Xcode is installed and has been opened once.");
            return NO;
        }
        touchFunction = (TouchFunction)dlsym(kit, "IndigoHIDMessageForMouseNSEvent");
        buttonFunction = (ButtonFunction)dlsym(kit, "IndigoHIDMessageForButton");
        keyFunction = (KeyFunction)dlsym(kit, "IndigoHIDMessageForKeyboardArbitrary");
        loaded = YES;
        return YES;
    }
}

BOOL HKEachDevice(NSString *developerDir, NSError **error, void (NS_NOESCAPE ^each)(id<HKDevice>)) {
    if (!HKLoad(developerDir, error)) return NO;
    Class type = NSClassFromString(@"SimServiceContext");
    if (![type respondsToSelector:@selector(sharedServiceContextForDeveloperDir:error:)]) {
        if (error) *error = problem(@"This version of Xcode isn’t supported yet.");
        return NO;
    }
    id context = [(id)type sharedServiceContextForDeveloperDir:developerDir error:error];
    id set = [context defaultDeviceSetWithError:error];
    if (!set) return NO;
    for (id device in [set devices]) each(device);
    return YES;
}

id<HKScreen> HKMainScreen(id<HKDevice> device) {
    for (id port in [(id<HKPorts>)[device io] ioPorts]) {
        id descriptor = [(id<HKPorts>)port descriptor];
        if (![descriptor respondsToSelector:@selector(enumerateScreensWithCompletionQueue:completionHandler:)]) continue;
        __block NSArray *screens = nil;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [(id<HKPorts>)descriptor enumerateScreensWithCompletionQueue:dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)
                                                   completionHandler:^(NSArray *found, NSError *failure) {
            screens = found;
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0) continue;
        id<HKScreen> main = nil;
        for (id<HKScreen> screen in screens) {
            if (!main || screen.screenProperties.screenID < main.screenProperties.screenID) main = screen;
        }
        if (main) return main;
    }
    return nil;
}

id<HKInputClient> HKMakeInputClient(id<HKDevice> device, NSError **error) {
    Class type = NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient");
    if (!type) {
        if (error) *error = problem(@"This version of Xcode doesn’t accept input from Hallkeeper yet.");
        return nil;
    }
    return (id<HKInputClient>)[(id<HKInputClientMaking>)[type alloc] initWithDevice:device error:error];
}

void *HKTouchMessage(double x, double y, uint64_t eventType) {
    CGPoint point = CGPointMake(x, y);
    return touchFunction ? touchFunction(&point, NULL, mainScreen, eventType, CGSizeMake(1, 1), 0) : NULL;
}

void *HKKeyMessage(uint32_t usage, BOOL down) {
    void *message = keyFunction ? keyFunction(usage, down ? 1 : 2) : NULL;
    // SimulatorKit fills in the old target, 0x38 bytes into the message.
    if (message) *(uint32_t *)((char *)message + 0x38) = mainScreen;
    return message;
}

void *HKHomeMessage(BOOL down) {
    return buttonFunction ? buttonFunction(0, down ? 1 : 2, mainScreen) : NULL;
}

BOOL HKRotate(id<HKDevice> device, uint32_t orientation, NSError **error) {
    mach_port_t port = [device lookup:@"PurpleWorkspacePort" error:error];
    if (!port) return NO;
    // A "device orientation changed" event, sent to the simulator's home screen process.
    union { mach_msg_header_t header; uint8_t bytes[112]; } message = {0};
    message.header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
    message.header.msgh_size = sizeof(message);
    message.header.msgh_remote_port = port;
    message.header.msgh_id = 0x7B;
    *(uint32_t *)(message.bytes + 0x18) = 50 | 0x20000; // the event's type, sent by the host
    *(uint32_t *)(message.bytes + 0x48) = 4;            // size of what follows
    *(uint32_t *)(message.bytes + 0x4C) = orientation;
    kern_return_t result = mach_msg(&message.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof(message), 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);
    if (result != KERN_SUCCESS && error) *error = problem(@"The simulator didn’t accept the rotation.");
    return result == KERN_SUCCESS;
}

void HKContentsChanged(CALayer *layer) {
    if ([layer respondsToSelector:@selector(setContentsChanged)]) [(id<HKLayer>)layer setContentsChanged];
}
