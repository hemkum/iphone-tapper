// simhelper: the iOS Simulator backend for tapper. Same stdin protocol as helper/ (tapper-helper):
//   d <id> <x> <y>   finger <id> (0..4) touches or moves to x,y (0..65535, portrait-normalized)
//   u <id>           lift finger <id>
//   r                lift all fingers
//   k                send a video key frame now
// With --app, stdout carries [tag u8][len u32 LE][payload] messages, the same framing as tapper-helper:
//   'S' status text, 'K' video key frame, 'F' video frame (Annex-B HEVC of the simulator screen).
//
// Touch: iOS 27 simulators run the same dtuhidd as a real iPhone. This talks to it exactly as CoreDevice's
// SimulatorCoreDevicePlugin does (found with REA): SimDevice lookup: -> xpc_endpoint_create_mach_port_4sim
// -> xpc_connection_create_from_endpoint -> xpc_connection_enable_sim2host_4sim. The messages are the
// device ones: {featureIdentifier, messageType:"Request", payload:{send:{_0:<58-byte report>, _1:257}}}.
// The legacy Indigo path (SimDeviceLegacyHIDClient) is not used: on iOS 27 dtuhidd suppresses it.
//
// Video: CoreSimulator's SimScreen gives the screen as an IOSurface and calls back once per new frame (the API
// facebook/idb FBFramebuffer uses). Each frame goes through the hardware HEVC encoder, so the app decodes the
// simulator exactly as it decodes the phone.
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <VideoToolbox/VideoToolbox.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <stdio.h>
#include <time.h>
#include <xpc/xpc.h>

// Private API declarations only. They resolve at run time.
@interface NSObject (SimPrivate)
+ (id)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)error;
- (id)defaultDeviceSetWithError:(NSError **)error;
- (NSDictionary *)devicesByUDID;
- (unsigned long long)state;
- (NSUUID *)UDID;
- (mach_port_t)lookup:(NSString *)name error:(NSError **)error;
- (id)io;
- (NSArray *)ioPorts;
- (id)descriptor;
- (CGSize)displaySize;
- (id)framebufferSurface;
- (void)registerScreenCallbacksWithUUID:(NSUUID *)uuid
                          callbackQueue:(dispatch_queue_t)queue
                          frameCallback:(void (^)(void))frame
                surfacesChangedCallback:(void (^)(id, id))surfaces
              propertiesChangedCallback:(void (^)(id))properties;
@end
xpc_endpoint_t xpc_endpoint_create_mach_port_4sim(mach_port_t port);
void xpc_connection_enable_sim2host_4sim(xpc_connection_t connection);

enum { FINGERS = 5, BOOTED = 3, MAIN_TOUCHSCREEN = 257 };
static const char *FEATURE = "com.apple.coredevice.feature.remote.universalhidservice";

static BOOL gApp;
static os_unfair_lock gOutLock = OS_UNFAIR_LOCK_INIT;

// Writes one framed message to stdout. The touch queue, the video queue and the encoder thread all call it.
static void emit(uint8_t tag, const void *data, uint32_t len) {
    uint8_t head[5] = {tag};
    memcpy(head + 1, &len, 4);
    os_unfair_lock_lock(&gOutLock);
    fwrite(head, 1, 5, stdout);
    fwrite(data, 1, len, stdout);
    fflush(stdout);
    os_unfair_lock_unlock(&gOutLock);
}

static void status(NSString *msg) {
    fprintf(stderr, "[simhelper] %s\n", msg.UTF8String);
    if (!gApp) return;
    NSData *d = [msg dataUsingEncoding:NSUTF8StringEncoding];
    emit('S', d.bytes, (uint32_t)d.length);
}

static xpc_connection_t gConn;
static uint16_t gX[FINGERS], gY[FINGERS];
static BOOL gDown[FINGERS], gLift[FINGERS];
static long gSent;

// 58-byte mainTouchscreen report, layout from idevice hid.rs (build_multitouch_report):
// [0x09][count][5][count x (state, x u16 LE, y u16 LE)]...[40..44]=02 00 00 00 [44..50]=48-bit timestamp.
// state = 0xC0|id while touching, id when lifting. A lifted finger is sent once more, then dropped.
// Fills r and clears the lift flags. Returns the number of contacts (0 = nothing to send).
static int buildReport(uint8_t r[58]) {
    memset(r, 0, 58);
    r[0] = 0x09;
    r[2] = FINGERS;
    int n = 0;
    for (int i = 0; i < FINGERS; i++) {
        if (!gDown[i] && !gLift[i]) continue;
        uint8_t *c = r + 3 + 5 * n++;
        c[0] = (gDown[i] ? 0xC0 : 0) | i;
        memcpy(c + 1, &gX[i], 2);
        memcpy(c + 3, &gY[i], 2);
        gLift[i] = NO;
    }
    r[1] = n;
    r[40] = 2;
    uint64_t ts = clock_gettime_nsec_np(CLOCK_REALTIME) & 0xFFFFFFFFFFFFull;
    memcpy(r + 44, &ts, 6);
    return n;
}

static void sendReport(void) {
    uint8_t r[58];
    if (buildReport(r) == 0) return;
    xpc_object_t send = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_data(send, "_0", r, sizeof r);
    xpc_dictionary_set_uint64(send, "_1", MAIN_TOUCHSCREEN);
    xpc_object_t payload = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_value(payload, "send", send);
    xpc_object_t msg = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(msg, "featureIdentifier", FEATURE);
    xpc_dictionary_set_string(msg, "messageType", "Request");
    xpc_dictionary_set_value(msg, "payload", payload);
    xpc_connection_send_message(gConn, msg);
    gSent++;
}

// Applies one command. Returns NO for a malformed command.
static BOOL apply(const char *line) {
    char cmd = 0;
    int id = -1;
    unsigned x = 0, y = 0;
    int n = sscanf(line, " %c %d %u %u", &cmd, &id, &x, &y);
    if (cmd == 'd' && n == 4 && id >= 0 && id < FINGERS) {
        gX[id] = MIN(x, 65535u);
        gY[id] = MIN(y, 65535u);
        gDown[id] = YES;
        gLift[id] = NO;
    } else if (cmd == 'u' && n >= 2 && id >= 0 && id < FINGERS) {
        if (gDown[id]) { gDown[id] = NO; gLift[id] = YES; }
    } else if (cmd == 'r') {
        for (int i = 0; i < FINGERS; i++) { gLift[i] |= gDown[i]; gDown[i] = NO; }
    } else if (cmd != 'k') {
        return NO;
    }
    return YES;
}

static id bootedDevice(NSString *udid, NSError **err) {
    dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW);
    NSString *dev = @"/Applications/Xcode.app/Contents/Developer";
    id ctx = [NSClassFromString(@"SimServiceContext") sharedServiceContextForDeveloperDir:dev error:err];
    id set = [ctx defaultDeviceSetWithError:err];
    for (id d in [set devicesByUDID].allValues) {
        if ([d state] != BOOTED) continue;
        if (!udid || [[d UDID].UUIDString isEqualToString:udid]) return d;
    }
    return nil;
}

// ---- Video ----
static dispatch_queue_t gVideoQ;  // serial: screen callbacks and encodes
static id gScreen;                // SimScreen proxy of the main display
static id gSurface;               // IOSurface that holds the current screen picture
static VTCompressionSessionRef gEnc;
static BOOL gWantKey;

// Encoder output (VideoToolbox thread): length-prefixed HEVC to Annex-B, with VPS/SPS/PPS before each key frame.
static void encoded(void *ref, void *frameRef, OSStatus st, VTEncodeInfoFlags flags, CMSampleBufferRef sb) {
    if (st != noErr || !sb) return;
    CFArrayRef atts = CMSampleBufferGetSampleAttachmentsArray(sb, false);
    BOOL key = !(atts && CFArrayGetCount(atts) > 0 &&
                 CFDictionaryContainsKey(CFArrayGetValueAtIndex(atts, 0), kCMSampleAttachmentKey_NotSync));
    static const uint8_t sc[4] = {0, 0, 0, 1};
    NSMutableData *out = [NSMutableData data];
    if (key) {
        CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sb);
        size_t count = 0;
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, 0, NULL, NULL, &count, NULL);
        for (size_t i = 0; i < count; i++) {
            const uint8_t *ps;
            size_t n;
            if (CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, i, &ps, &n, NULL, NULL) != noErr) continue;
            [out appendBytes:sc length:4];
            [out appendBytes:ps length:n];
        }
    }
    CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
    size_t total = CMBlockBufferGetDataLength(bb);
    NSMutableData *avcc = [NSMutableData dataWithLength:total];
    if (CMBlockBufferCopyDataBytes(bb, 0, total, avcc.mutableBytes) != kCMBlockBufferNoErr) return;
    const uint8_t *p = avcc.bytes;
    for (size_t off = 0; off + 4 <= total;) {
        uint32_t n;
        memcpy(&n, p + off, 4);
        n = CFSwapInt32BigToHost(n);
        off += 4;
        if (n > total - off) break;
        [out appendBytes:sc length:4];
        [out appendBytes:p + off length:n];
        off += n;
    }
    emit(key ? 'K' : 'F', out.bytes, (uint32_t)out.length);
}

// Encodes the current screen picture. Runs on gVideoQ.
static void encodeFrame(void) {
    IOSurfaceRef surf = (__bridge IOSurfaceRef)gSurface;
    if (!surf) return;
    if (!gEnc) {
        int32_t w = (int32_t)IOSurfaceGetWidth(surf), h = (int32_t)IOSurfaceGetHeight(surf);
        NSDictionary *spec = @{(id)kVTVideoEncoderSpecification_EnableLowLatencyRateControl: @YES};
        if (VTCompressionSessionCreate(NULL, w, h, kCMVideoCodecType_HEVC, (__bridge CFDictionaryRef)spec, NULL, NULL, encoded, NULL, &gEnc) != noErr &&
            VTCompressionSessionCreate(NULL, w, h, kCMVideoCodecType_HEVC, NULL, NULL, NULL, encoded, NULL, &gEnc) != noErr) {
            status(@"error: no HEVC encoder, video is off");
            gSurface = nil;
            return;
        }
        VTSessionSetProperty(gEnc, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
        VTSessionSetProperty(gEnc, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
        VTSessionSetProperty(gEnc, kVTCompressionPropertyKey_AverageBitRate, (__bridge CFNumberRef)@8000000);
        VTSessionSetProperty(gEnc, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, (__bridge CFNumberRef)@5);
        gWantKey = YES;
    }
    CVPixelBufferRef pb = NULL;
    if (CVPixelBufferCreateWithIOSurface(NULL, surf, NULL, &pb) != kCVReturnSuccess) return;
    NSDictionary *opts = gWantKey ? @{(id)kVTEncodeFrameOptionKey_ForceKeyFrame: @YES} : nil;
    gWantKey = NO;
    VTCompressionSessionEncodeFrame(gEnc, pb, CMClockGetTime(CMClockGetHostTimeClock()), kCMTimeInvalid,
                                    (__bridge CFDictionaryRef)opts, NULL, NULL);
    CVPixelBufferRelease(pb);
}

// Runs on gVideoQ. A new size needs a new encoder.
static void setSurface(id surface) {
    IOSurfaceRef old = (__bridge IOSurfaceRef)gSurface, s = (__bridge IOSurfaceRef)surface;
    if (gEnc && (!old || IOSurfaceGetWidth(old) != IOSurfaceGetWidth(s) || IOSurfaceGetHeight(old) != IOSurfaceGetHeight(s))) {
        VTCompressionSessionInvalidate(gEnc);
        CFRelease(gEnc);
        gEnc = NULL;
    }
    gSurface = surface;
}

static void startVideo(id device) {
    Class surfaceClass = NSClassFromString(@"IOSurface");
    for (id port in [[device io] ioPorts]) {
        id d = [port descriptor];
        if ([d conformsToProtocol:objc_getProtocol("SimDisplayIOSurfaceRenderable")] && [d displaySize].width > 0) {
            gScreen = d;
            break;
        }
    }
    if (!gScreen) { status(@"no simulator screen found: video is off"); return; }
    gVideoQ = dispatch_queue_create("tapper.sim.video", DISPATCH_QUEUE_SERIAL);
    id first = [gScreen framebufferSurface];
    [gScreen registerScreenCallbacksWithUUID:[NSUUID UUID]
        callbackQueue:gVideoQ
        frameCallback:^{ encodeFrame(); }
        surfacesChangedCallback:^(id a, id b) {
            if ([a isKindOfClass:surfaceClass]) { setSurface(a); encodeFrame(); }
        }
        propertiesChangedCallback:^(id props) {}];
    dispatch_async(gVideoQ, ^{
        if (!gSurface && [first isKindOfClass:surfaceClass]) setSurface(first);
        encodeFrame();
    });
}

#ifdef SELFTEST
// Checks the report bytes against idevice's multitouch_report_layout test vector.
int main(void) {
    gConn = NULL;
    apply("d 2 4660 22136"); // 0x1234, 0x5678
    apply("d 3 39612 57072"); // 0x9ABC, 0xDEF0
    apply("u 3");
    uint8_t r[58];
    buildReport(r);
    const uint8_t want[13] = {0x09, 2, 5, 0xC2, 0x34, 0x12, 0x78, 0x56, 0x03, 0xBC, 0x9A, 0xF0, 0xDE};
    if (memcmp(r, want, sizeof want) || r[40] != 2) { puts("FAIL: report layout"); return 1; }
    if (buildReport(r) != 1 || r[3] != 0xC2) { puts("FAIL: a lifted finger must be sent only once"); return 1; }
    if (apply("d 5 1 1") || apply("x") || !apply("r")) { puts("FAIL: command parsing"); return 1; }
    puts("ok");
    return 0;
}
#else
int main(int argc, const char *argv[]) {
    // A closed stdout (the app quit) must not kill this process before it lifts the fingers at stdin EOF.
    signal(SIGPIPE, SIG_IGN);
    @autoreleasepool {
        NSString *udid = nil;
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "--app")) gApp = YES;
            else if (!strcmp(argv[i], "--udid") && i + 1 < argc) udid = @(argv[++i]);
        }
        NSError *err = nil;
        id device = bootedDevice(udid, &err);
        if (!device) { status([NSString stringWithFormat:@"error: no booted simulator %@", err ?: @""]); return 1; }
        mach_port_t port = [device lookup:@(FEATURE) error:&err];
        if (port == MACH_PORT_NULL) { status([NSString stringWithFormat:@"error: no dtuhidd in this simulator (needs iOS 27+): %@", err]); return 1; }

        dispatch_queue_t q = dispatch_queue_create("tapper.sim", DISPATCH_QUEUE_SERIAL);
        gConn = xpc_connection_create_from_endpoint(xpc_endpoint_create_mach_port_4sim(port));
        xpc_connection_set_target_queue(gConn, q);
        xpc_connection_set_event_handler(gConn, ^(xpc_object_t ev) {
            if (xpc_get_type(ev) == XPC_TYPE_ERROR) {
                status([NSString stringWithFormat:@"error: dtuhidd connection: %s", xpc_dictionary_get_string(ev, XPC_ERROR_KEY_DESCRIPTION)]);
                exit(1);
            }
        });
        xpc_connection_enable_sim2host_4sim(gConn);
        xpc_connection_resume(gConn);

        // A round trip proves the connection before input arrives.
        xpc_object_t list = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_string(list, "featureIdentifier", FEATURE);
        xpc_dictionary_set_string(list, "messageType", "Request");
        xpc_object_t pl = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_value(pl, "connectedServices", xpc_dictionary_create(NULL, NULL, 0));
        xpc_dictionary_set_value(list, "payload", pl);
        xpc_object_t reply = xpc_connection_send_message_with_reply_sync(gConn, list);
        if (!xpc_dictionary_get_value(reply, "connectedServices")) { status(@"error: dtuhidd did not list its HID services"); return 1; }
        status([NSString stringWithFormat:@"connected to simulator %@", [device UDID].UUIDString]);
        status(@"ready");
        if (gApp) startVideo(device);

        // Same as the device helper: re-send held fingers every 50 ms, like a real digitizer.
        dispatch_source_t keepalive = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
        dispatch_source_set_timer(keepalive, DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(keepalive, ^{
            for (int i = 0; i < FINGERS; i++) if (gDown[i]) { sendReport(); return; }
        });
        dispatch_resume(keepalive);

        char line[128];
        NSDate *t0 = [NSDate date];
        while (fgets(line, sizeof line, stdin)) {
            if (line[0] == 'k') {
                if (gVideoQ) dispatch_async(gVideoQ, ^{ gWantKey = YES; encodeFrame(); });
                continue;
            }
            NSString *copy = @(line);
            dispatch_async(q, ^{
                if (!apply(copy.UTF8String)) fprintf(stderr, "[simhelper] bad command: %s", copy.UTF8String);
                sendReport();
            });
        }
        dispatch_sync(q, ^{ apply("r"); sendReport(); }); // never leave a finger down
        xpc_connection_send_barrier(gConn, ^{});
        [NSThread sleepForTimeInterval:0.1];
        status([NSString stringWithFormat:@"stopped: %ld reports in %.1fs", gSent, -t0.timeIntervalSinceNow]);
    }
    return 0;
}
#endif
