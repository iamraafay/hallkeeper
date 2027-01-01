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
@protocol HKLayer
- (void)setContentsChanged;
@end

static NSError *problem(NSString *text) {
    return [NSError errorWithDomain:@"Hallkeeper" code:1 userInfo:@{NSLocalizedDescriptionKey: text}];
}

static BOOL load(NSError **error) {
    if (dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) return YES;
    if (error) *error = problem(@"Xcode’s simulators couldn’t be reached. Check that Xcode is installed and has been opened once.");
    return NO;
}

BOOL HKEachDevice(NSString *developerDir, NSError **error, void (NS_NOESCAPE ^each)(id<HKDevice>)) {
    if (!load(error)) return NO;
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

const char *const HKInputService = "com.apple.coredevice.feature.remote.hid.digitizer";

xpc_connection_t HKConnectInput(id<HKDevice> device, NSError **error) {
    // libxpc's own functions for reaching from a Mac process into a simulator.
    xpc_endpoint_t (*endpointFromPort)(mach_port_t) = dlsym(RTLD_DEFAULT, "xpc_endpoint_create_mach_port_4sim");
    void (*allowSimulator)(xpc_connection_t) = dlsym(RTLD_DEFAULT, "xpc_connection_enable_sim2host_4sim");
    if (!endpointFromPort || !allowSimulator) {
        if (error) *error = problem(@"This version of macOS doesn’t let Hallkeeper control simulators yet.");
        return nil;
    }
    mach_port_t port = [device lookup:@(HKInputService) error:error];
    if (!port) return nil;
    xpc_connection_t connection = xpc_connection_create_from_endpoint(endpointFromPort(port));
    // Without this, messages vanish and nothing says so.
    allowSimulator(connection);
    return connection;
}

uint32_t HKStanding(id<HKDevice> device) {
    uint64_t state = 0;
    if (![(id)device respondsToSelector:@selector(darwinNotificationGetState:name:error:)]) return 0;
    return [device darwinNotificationGetState:&state name:@"com.apple.backboardd.rawOrientation" error:nil] ? (uint32_t)state : 0;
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
