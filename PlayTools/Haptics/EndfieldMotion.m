// Endfield 1.7.2 drops Wwise_Motion when leaving touch mode. Request an
// independent, indexed output via the app's public static audio adapter.
// Do not patch code or write into the game's audio manager or its ID cache.
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#import <PlayTools/PlayTools-Swift.h>
#import <dlfcn.h>
#import <stdatomic.h>
#import <math.h>
#import "EndfieldPCM.h"
#import "EndfieldStream.h"
#import "EndfieldDrain.h"
#import "EndfieldPlayer.h"

extern BOOL PHObservedPhoneEngine(void);

#define MotionLog(...) [PlayHapticsBridge trace:[NSString stringWithFormat:@"Wwise " __VA_ARGS__]]

// Resolve only the public C exports of the already loaded Unity runtime.
// The timer runs on the main thread and never attaches a worker to the VM.
typedef struct {
    void *(*domain_get)(void);
    void **(*domain_get_assemblies)(void *, size_t *);
    void *(*assembly_get_image)(void *);
    const char *(*image_get_name)(void *);
    void *(*thread_current)(void);
    void *(*class_from_name)(void *, const char *, const char *);
    void *(*class_get_nested_types)(void *, void **);
    const char *(*class_get_name)(void *);
    void *(*class_get_method_from_name)(void *, const char *, int);
    uint32_t (*method_get_flags)(void *, uint32_t *);
    void *(*method_get_return_type)(void *);
    void *(*method_get_param)(void *, uint32_t);
    int (*type_get_type)(void *);
    bool (*type_is_byref)(void *);
    void *(*string_new)(const char *);
    void *(*runtime_invoke)(void *, void *, void **, void **);
    void *(*object_unbox)(void *);
    void *(*get_corlib)(void);
    void *(*class_from_type)(void *);
    void *(*class_get_element_class)(void *);
    void *(*array_new)(void *, uintptr_t);
    uint32_t (*array_object_header_size)(void);
    void *(*object_new)(void *);
    uintptr_t (*gchandle_new)(void *, bool);
    void *(*gchandle_get_target)(uintptr_t);
    void (*gchandle_free)(uintptr_t);
} MotionAPI;

static MotionAPI api;
static void *initialized, *inputType, *deviceID, *addOutput, *removeOutput;
static void *setVolume;
static BOOL configureOutput;
static atomic_bool ownsIndexedOutput, motionSignal;

void PHObservedMotionSignal(void) {
    atomic_store(&motionSignal, true);
}
static uint64_t outputID;
static __weak GCController *outputController;
static NSInteger outputIndex;

BOOL PHOwnsEndfieldOutput(void) {
    return atomic_load(&ownsIndexedOutput);
}

static BOOL loadAPI(void *handle) {
#define LOAD(name) if (!(api.name = dlsym(handle, "il2cpp_" #name))) return NO
    LOAD(domain_get);
    LOAD(domain_get_assemblies);
    LOAD(assembly_get_image);
    LOAD(image_get_name);
    LOAD(thread_current);
    LOAD(class_from_name);
    LOAD(class_get_nested_types);
    LOAD(class_get_name);
    LOAD(class_get_method_from_name);
    LOAD(method_get_flags);
    LOAD(method_get_return_type);
    LOAD(method_get_param);
    LOAD(type_get_type);
    LOAD(type_is_byref);
    LOAD(string_new);
    LOAD(runtime_invoke);
    LOAD(object_unbox);
#undef LOAD
    if (PlaySettings.shared.hapticsEndfieldProbe || PlaySettings.shared.hapticsEndfieldPCM) {
#define OPTIONAL(name) api.name = dlsym(handle, "il2cpp_" #name)
        OPTIONAL(get_corlib);
        OPTIONAL(class_from_type);
        OPTIONAL(class_get_element_class);
        OPTIONAL(array_new);
        OPTIONAL(array_object_header_size);
        OPTIONAL(object_new);
        OPTIONAL(gchandle_new);
        OPTIONAL(gchandle_get_target);
        OPTIONAL(gchandle_free);
#undef OPTIONAL
    }
    return YES;
}

// ECMA-335 element types. A negative entry denotes a by-reference parameter.
enum { VoidType = 1, BooleanType = 2, I32 = 8, U32 = 9, U64 = 11, FloatType = 12,
       StringType = 14, ValueType = 17, ClassType = 18, ArrayType = 29 };
static void *method(void *cls, const char *name, int result, int count, const int *args) {
    if (!cls) return NULL;
    void *entry = api.class_get_method_from_name(cls, name, count);
    uint32_t flags = 0;
    if (!entry || (api.method_get_flags(entry, &flags) & 0x17) != 0x16) return NULL;
    for (int i = -1; i < count; ++i) {
        void *type = i < 0 ? api.method_get_return_type(entry) : api.method_get_param(entry, i);
        int expected = i < 0 ? result : args[i];
        if (!type || api.type_get_type(type) != abs(expected) || api.type_is_byref(type) != (expected < 0)) {
            MotionLog(@"incompatible %s argument %d", name, i);
            return NULL;
        }
    }
    return entry;
}

static void resolveProbe(void *sound);

static BOOL resolveAudio(void *domain) {
    size_t count = 0;
    void **assemblies = api.domain_get_assemblies(domain, &count);
    void *adapter = NULL, *device = NULL, *info = NULL;
    for (size_t i = 0; assemblies && i < count; ++i) {
        void *image = api.assembly_get_image(assemblies[i]);
        const char *name = image ? api.image_get_name(image) : NULL;
        if (!name) continue;
        if (!strcmp(name, "AK.Wwise.Unity.API.dll")) {
            void *sound = api.class_from_name(image, "", "AkSoundEngine");
            resolveProbe(sound);
            setVolume = method(sound, "SetOutputVolume", ValueType, 2, (int[]){ U64, FloatType });
        }
        if (!strcmp(name, "Audio.Beyond.dll"))
            adapter = api.class_from_name(image, "Beyond.Audio", "AudioAdapter");
        if (!strcmp(name, "Common.Beyond.dll"))
            info = api.class_from_name(image, "Beyond", "DeviceInfo");
    }
    if (!adapter || !info) return NO;
    void *iterator = NULL;
    while ((device = api.class_get_nested_types(adapter, &iterator))) {
        if (!strcmp(api.class_get_name(device), "Device")) break;
    }
    initialized = method(adapter, "get_isEngineInitialized", BooleanType, 0, NULL);
    inputType = method(info, "get_inputType", ValueType, 0, NULL);
    deviceID = method(device, "GetDeviceIDFromPlayerIndexIOSOnly", U32, 1, (int[]){ I32 });
    addOutput = method(device, "AddOutput", BooleanType, 3, (int[]){ StringType, U32, -U64 });
    removeOutput = method(device, "RemoveOutputDevice", BooleanType, 1, (int[]){ U64 });
    return initialized && inputType && deviceID && addOutput && removeOutput;
}

static BOOL callAudio(void *entry, void **params, void *result, size_t size) {
    void *exception = NULL;
    void *boxed = api.runtime_invoke(entry, NULL, params, &exception);
    if (!boxed || exception) return NO;
    void *value = api.object_unbox(boxed);
    if (!value) return NO;
    memcpy(result, value, size);
    return YES;
}

// Optional Phase 2 measurement. Only the indexed Motion device is registered.
// Never clear global capture data or persist samples. Stop after ~3 seconds of
// active signal, a two-minute timeout, or an output change, whichever is first.
static struct {
    void *start, *stop, *count, *read, *rate, *floatClass, *configuration;
    uint32_t header, rateHz, channels;
    uint64_t total, positive, negative, over, crossings;
    float low, high, last;
    CFTimeInterval began;
    BOOL available, running, done;
    MotionConverter converter;
    uint32_t blocks, audible, maxBatch, deliveries, late;
    int minByte, maxByte;
    CFTimeInterval lastDelivery, maxGap;
} probe;

static void resolveProbe(void *sound) {
    if (!(PlaySettings.shared.hapticsEndfieldProbe || PlaySettings.shared.hapticsEndfieldPCM) || !sound || !api.get_corlib || !api.array_new ||
        !api.array_object_header_size || !api.class_from_type || !api.class_get_element_class) return;
    probe.start = method(sound, "StartDeviceCapture", VoidType, 1, (int[]){ U64 });
    probe.stop = method(sound, "StopDeviceCapture", VoidType, 1, (int[]){ U64 });
    probe.count = method(sound, "UpdateCaptureSampleCount", U32, 1, (int[]){ U64 });
    probe.read = method(sound, "GetCaptureSamples", U32, 3, (int[]){ U64, ArrayType, U32 });
    probe.rate = method(sound, "GetSampleRate", U32, 0, NULL);
    probe.configuration = method(sound, "GetOutputDeviceConfiguration", ValueType, 3,
                                 (int[]){ U64, ClassType, ClassType });
    probe.header = api.array_object_header_size();
    probe.floatClass = api.class_from_name(api.get_corlib(), "System", "Single");
    if (!probe.start || !probe.stop || !probe.count || !probe.read || !probe.rate ||
        !probe.floatClass || probe.header != 32) return;
    void *array = api.class_from_type(api.method_get_param(probe.read, 1));
    probe.available = array && api.class_get_element_class(array) == probe.floatClass;
    MotionLog(@"motion probe available=%d", probe.available);
}

static void *instanceMethod(void *cls, const char *name, int result) {
    void *entry = cls ? api.class_get_method_from_name(cls, name, 0) : NULL;
    uint32_t flags = 0;
    if (!entry || (api.method_get_flags(entry, &flags) & 0x17) != 6 ||
        api.type_get_type(api.method_get_return_type(entry)) != result) return NULL;
    return entry;
}

// Query the negotiated layout. Silence, skipped buffers and rate alone cannot
// distinguish mono from a stereo sink with gaps.
static uint32_t channelCount(void) {
    if (!probe.configuration || !api.object_new) return 0;
    void *config = api.class_from_type(api.method_get_param(probe.configuration, 1));
    void *caps = api.class_from_type(api.method_get_param(probe.configuration, 2));
    if (!config || !caps || strcmp(api.class_get_name(config), "AkChannelConfig") ||
        strcmp(api.class_get_name(caps), "Ak3DAudioSinkCapabilities")) return 0;
    void *makeConfig = instanceMethod(config, ".ctor", VoidType);
    void *makeCaps = instanceMethod(caps, ".ctor", VoidType);
    void *disposeConfig = instanceMethod(config, "Dispose", VoidType);
    void *disposeCaps = instanceMethod(caps, "Dispose", VoidType);
    void *channels = instanceMethod(config, "get_uNumChannels", U32);
    if (!makeConfig || !makeCaps || !disposeConfig || !disposeCaps || !channels) return 0;
    void *layout = api.object_new(config), *capabilities = api.object_new(caps), *exception = NULL;
    if (!layout || !capabilities) return 0;
    api.runtime_invoke(makeConfig, layout, NULL, &exception);
    if (exception) return 0;
    api.runtime_invoke(makeCaps, capabilities, NULL, &exception);
    uint32_t count = 0;
    if (!exception) {
        int32_t status = 0;
        if (callAudio(probe.configuration, (void *[]){ &outputID, layout, capabilities }, &status, sizeof(status))
            && status == 1) {
            void *boxed = api.runtime_invoke(channels, layout, NULL, &exception);
            if (boxed && !exception) memcpy(&count, api.object_unbox(boxed), sizeof(count));
        }
        api.runtime_invoke(disposeCaps, capabilities, NULL, &exception);
    }
    api.runtime_invoke(disposeConfig, layout, NULL, &exception);
    return count;
}

// No socket or HID calls. Measure delivery under gameplay load before deciding
// if a main-thread producer is viable. The first active poll arms fast polling.
static NSTimer *fastPoll;
static void measureBlock(void *context, const int8_t *pcm) {
    (void)context;
    BOOL nonzero = NO;
    for (unsigned i = 0; i < MotionFrames; ++i) {
        int value = pcm[2 * i];
        probe.minByte = MIN(probe.minByte, value);
        probe.maxByte = MAX(probe.maxByte, value);
        nonzero |= value != 0;
    }
    ++probe.blocks;
    probe.audible += nonzero;
}

static void endMeasurement(void) {
    [fastPoll invalidate];
    fastPoll = nil;
    if (probe.blocks) {
        MotionLog(@"PCM blocks=%u nonzero=%u range=[%d,%d] deliveries=%u gapsOver21ms=%u maxGapMs=%.1f maxBatch=%u",
                  probe.blocks, probe.audible, probe.minByte, probe.maxByte, probe.deliveries,
                  probe.late, probe.maxGap * 1000, probe.maxBatch);
    }
    // Discard any partial block and filter tail between output lifetimes.
    probe.converter = (MotionConverter){0};
    probe.lastDelivery = 0;
}

static void stopProbe(BOOL done) {
    if (!probe.running) return;
    endMeasurement();
    void *exception = NULL;
    api.runtime_invoke(probe.stop, NULL, (void *[]){ &outputID }, &exception);
    probe.running = NO;
    probe.done = done || exception != NULL;
    MotionLog(@"motion probe stopped ok=%d total=%llu positive=%llu negative=%llu range=[%.4f,%.4f] over=%llu crossings=%llu",
              !exception, probe.total, probe.positive, probe.negative, probe.low, probe.high, probe.over, probe.crossings);
}

static void pollProbe(void) {
    if (!probe.available || probe.done || !outputID) return;
    CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!probe.running) {
        // Loading can stall the main run loop for tens of seconds. Avoid
        // registering an unconsumed Wwise capture queue during that time.
        if (!atomic_load(&motionSignal)) return;
        probe.channels = channelCount();
        if (!callAudio(probe.rate, NULL, &probe.rateHz, sizeof(probe.rateHz)) || !probe.rateHz) {
            probe.done = YES;
            return;
        }
        void *exception = NULL;
        api.runtime_invoke(probe.start, NULL, (void *[]){ &outputID }, &exception);
        probe.running = !exception;
        probe.done = !probe.running;
        probe.began = now;
        MotionLog(@"motion probe requested=%d rate=%u channels=%u", probe.running, probe.rateHz, probe.channels);
        return;
    }
    uint32_t count = 0, read = 0;
    if (now - probe.began >= 120 ||
        !callAudio(probe.count, (void *[]){ &outputID }, &count, sizeof(count)) || count > 65536) {
        MotionLog(@"motion probe limit or unavailable count=%u elapsed=%.2f", count, now - probe.began);
        stopProbe(YES);
        return;
    }
    if (!count) return;
    void *samples = api.array_new(probe.floatClass, count);
    if (!samples || !callAudio(probe.read, (void *[]){ &outputID, samples, &count }, &read, sizeof(read))
        || read != count) {
        MotionLog(@"motion probe read failed expected=%u got=%u", count, read);
        stopProbe(YES);
        return;
    }
    const float *data = (const float *)((const uint8_t *)samples + probe.header);
    uint64_t previous = probe.positive + probe.negative;
    for (uint32_t i = 0; i < read; ++i) {
        float x = data[i];
        if (!isfinite(x)) { stopProbe(YES); return; }
        probe.low = fminf(probe.low, x);
        probe.high = fmaxf(probe.high, x);
        probe.over += fabsf(x) > 1;
        if (fabsf(x) <= 0.0001f) continue;
        probe.positive += x > 0;
        probe.negative += x < 0;
        probe.crossings += x * probe.last < 0;
        probe.last = x;
    }
    if (probe.channels == 1 && probe.rateHz == 48000 && probe.positive + probe.negative) {
        if (!fastPoll) {
            motionInit(&probe.converter);
            fastPoll = [NSTimer scheduledTimerWithTimeInterval:0.004 repeats:YES block:^(NSTimer *timer) {
                if (!api.domain_get() || !api.thread_current()) {
                    [timer invalidate];
                    fastPoll = nil;
                    return;
                }
                bool ready = false;
                if (!callAudio(initialized, NULL, &ready, sizeof(ready)) || !ready) {
                    endMeasurement();
                    probe.running = NO;
                    probe.done = YES;
                    return;
                }
                pollProbe();
            }];
        } else {
            CFTimeInterval gap = now - probe.lastDelivery;
            probe.maxGap = MAX(probe.maxGap, gap);
            probe.late += gap > MotionFrames / 3000.0;
            probe.deliveries++;
            probe.maxBatch = MAX(probe.maxBatch, read);
        }
        probe.lastDelivery = now;
        motionPush(&probe.converter, data, read, measureBlock, NULL);
    }
    probe.total += read;
    uint64_t active = probe.positive + probe.negative;
    if (probe.total == read || (!previous && active) || previous / probe.rateHz != active / probe.rateHz) {
        MotionLog(@"motion probe batch=%u total=%llu positive=%llu negative=%llu range=[%.4f,%.4f]",
                  read, probe.total, probe.positive, probe.negative, probe.low, probe.high);
    }
    if (active >= 3ULL * probe.rateHz) stopProbe(YES);
}

// Continuous mode is separate from the bounded diagnostic. All Unity calls
// stay on the game's main thread. No HID I/O, sleeping or blocking socket
// operations belong here. The writer owns report timing and disconnection.
static struct {
    int fd;
    uint64_t retry, heartbeat, lastData;
    uintptr_t buffer;
    MotionConverter converter;
    unsigned packets, nonzero, skips;
    BOOL capturing, acknowledged, failed;
    float gain;
} live = {.fd = -1};

static NSTimer *streamTimer;
static atomic_bool playingPCM;
BOOL PHPlayingPCM(void) { return atomic_load(&playingPCM); }

static void endStream(BOOL canInvoke) {
    atomic_store(&playingPCM, false);
    [streamTimer invalidate];
    streamTimer = nil;
    if (live.fd >= 0) close(live.fd);
    if (canInvoke && live.capturing) {
        void *exception = NULL;
        api.runtime_invoke(probe.stop, NULL, (void *[]){ &outputID }, &exception);
        if (exception) MotionLog(@"PCM capture stop failed");
    }
    if (canInvoke && live.buffer) api.gchandle_free(live.buffer);
    if (live.capturing || live.fd >= 0) {
        MotionLog(@"PCM closed packets=%u nonzero=%u gaps=%u", live.packets, live.nonzero, live.skips);
    }
    live = (typeof(live)){ .fd = -1, .retry = motionNow() + 1000000000 };
}

static void forwardBlock(void *context, const int8_t *pcm) {
    (void)context;
    if (live.failed) return;
    if (!motionSend(live.fd, pcm)) {
        live.failed = YES;
        return;
    }
    static const int8_t zero[128];
    ++live.packets;
    if (memcmp(zero, pcm, sizeof(zero))) ++live.nonzero;
    if (live.packets == 1 || live.packets % 500 == 0) {
        MotionLog(@"PCM packets=%u nonzero=%u gaps=%u", live.packets, live.nonzero, live.skips);
    }
}

static uint32_t readStreamChunk(void *samples, uint32_t count) {
    uint32_t actual = 0;
    return callAudio(probe.read, (void *[]){ &outputID, samples, &count }, &actual, sizeof(actual)) ? actual : 0;
}

static BOOL streamData(void) {
    uint64_t now = motionNow();
    char beats[32];
    ssize_t n = recv(live.fd, beats, sizeof(beats), 0);
    if (n > 0 && beats[n-1] == 'P') {
        live.acknowledged = YES;
        live.heartbeat = now;
    } else if (n >= 0 || errno != EAGAIN || now - live.heartbeat > 250000000) {
        return NO;
    }
    if (!live.acknowledged) return YES;
    if (!live.capturing) {
        void *exception = NULL;
        api.runtime_invoke(probe.start, NULL, (void *[]){ &outputID }, &exception);
        if (exception) return NO;
        live.capturing = YES;
        live.lastData = now;
        motionInit(&live.converter);
        return YES;
    }
    void *samples = api.gchandle_get_target(live.buffer);
    if (!samples) return NO;
    uint32_t total = 0, count = 0;
    if (!callAudio(probe.count, (void *[]){ &outputID }, &total, sizeof(total)) ||
        !drainMotion(total, readStreamChunk, samples, &count)) {
        // A second count on a partially drained list can crash Wwise.
        probe.available = NO;
        MotionLog(@"PCM incomplete read total=%u, disabling capture for this launch", total);
        return NO;
    }
    if (!count) return now - live.lastData < 300000000;
    live.lastData = now;
    const float *data = (const float *)((const uint8_t *)samples + probe.header);
    // A stalled main thread may return many old frames at once. Restart the
    // filter with only the freshest 21 ms, never replay a backlog of impacts.
    if (total > 3072) {
        ++live.skips;
        if (count > 1024) { data += count - 1024; count = 1024; }
        motionInit(&live.converter);
    }
    if (live.gain != 1) {
        float scaled[3072];
        for (unsigned i = 0; i < count; i++) scaled[i] = data[i] * live.gain;
        motionPush(&live.converter, scaled, count, forwardBlock, NULL);
    } else {
        motionPush(&live.converter, data, count, forwardBlock, NULL);
    }
    if (!live.failed && live.packets && !PHPlayingPCM()) {
        atomic_store(&playingPCM, true);
        MotionLog(@"PCM live 48000 Hz mono -> 3000 Hz dual mono, native intensity muted");
    }
    return !live.failed;
}

static void prepareStream(void) {
    if (!probe.available || streamTimer || motionNow() < live.retry ||
        !api.gchandle_new || !api.gchandle_get_target || !api.gchandle_free) return;
    // Wait out initial loading. If the first cue arrives sooner, the ordinary
    // player covers that cue until the first confirmed conversion.
    if (!atomic_load(&motionSignal)) return;
    NSString *cache = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (!cache) return;
    NSString *path = [cache stringByAppendingPathComponent:@"ef-pcm"];
    live.fd = motionConnect(path.fileSystemRepresentation);
    if (live.fd < 0) {
        static int lastError;
        if (lastError != errno) {
            lastError = errno;
            MotionLog(@"PCM writer unavailable errno=%d, retaining native rumble", lastError);
        }
        live.retry = motionNow() + 1500000000;
        return;
    }
    uint32_t rate = 0;
    uint32_t channels = channelCount();
    if (!callAudio(probe.rate, NULL, &rate, sizeof(rate)) || rate != 48000 || channels != 1) {
        MotionLog(@"PCM unsupported rate=%u channels=%u", rate, channels);
        endStream(YES);
        return;
    }
    void *array = api.array_new(probe.floatClass, CaptureCapacity);
    if (!array || !(live.buffer = api.gchandle_new(array, true))) { endStream(YES); return; }
    live.heartbeat = motionNow();
    live.gain = fminf(1.5f, fmaxf(0, PlaySettings.shared.hapticsIntensity));
    streamTimer = [NSTimer scheduledTimerWithTimeInterval:0.004 repeats:YES block:^(NSTimer *timer) {
        if (!api.domain_get() || !api.thread_current()) { endStream(NO); return; }
        bool ready = false;
        if (!callAudio(initialized, NULL, &ready, sizeof(ready)) || !ready) { endStream(NO); return; }
        if (!PHOwnsEndfieldOutput() || UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
            !streamData()) endStream(YES);
    }];
}

static void clearOutput(void) {
    if (streamTimer) endStream(NO);
    if (probe.running) endMeasurement();
    probe.running = NO;
    atomic_store(&ownsIndexedOutput, false);
    outputController = nil;
    outputID = 0;
}

static BOOL updateMotion(void) {
    bool ready = false;
    if (!callAudio(initialized, NULL, &ready, sizeof(ready))) return NO;
    if (!ready) {
        clearOutput();
        return YES;
    }
    int32_t mode = -1;
    if (!callAudio(inputType, NULL, &mode, sizeof(mode))) return NO;
    static int32_t previousMode = -1;
    static CFTimeInterval retryAfter;
    if (mode != previousMode) {
        MotionLog(@"input=%d (0=keyboard 1=touch 2=controller)", mode);
        previousMode = mode;
        retryAfter = NSProcessInfo.processInfo.systemUptime + 0.5; // let the game's own route settle
    }
    GCController *pad = GCController.current;
    if (!pad) {
        NSArray<GCController *> *controllers = GCController.controllers;
        if (controllers.count == 1) pad = controllers.firstObject;
    }
    BOOL active = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    BOOL eligible = mode == 2 && active && [pad.vendorName containsString:@"DualSense"] && pad.haptics;
    CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    BOOL external = eligible && !PHOwnsEndfieldOutput() && PlayHapticsBridge.shared.hasActiveExternalControllerHaptics;
    if (eligible && !external && now >= retryAfter && pad.playerIndex == GCControllerPlayerIndexUnset) {
        NSArray<GCController *> *controllers = GCController.controllers;
        if (assignMotionPlayer(pad, controllers)) {
            MotionLog(@"assigned sole DualSense player index -1 -> 0");
        }
    }
    NSInteger player = pad ? pad.playerIndex : GCControllerPlayerIndexUnset;
    BOOL wanted = eligible && player >= 0 && player <= 3;
    static NSString *lastReason;
    NSString *reason = mode != 2 ? @"other input" : !active ? @"background" :
        !pad ? @"no current controller" : !eligible ? @"no DualSense haptics" :
        !wanted ? @"unassigned player" : external ? @"external engine" : @"ready";
    if (reason != lastReason) {
        MotionLog(@"route=%@ index=%ld", reason, (long)player);
        lastReason = reason;
    }
    if (PHOwnsEndfieldOutput()) {
        if (wanted && pad == outputController && outputIndex == player) {
            // AddOutput is asynchronous. Allow one timer tick for the sink to open.
            if (configureOutput && setVolume && PlaySettings.shared.hapticsEndfieldPunch) {
                // Preserve peak differences before Apple's Motion sink clamps them.
                float gain = 0.60f;
                int32_t status = 0;
                BOOL ok = callAudio(setVolume, (void *[]){ &outputID, &gain }, &status, sizeof(status));
                MotionLog(@"output gain=%.2f accepted=%d status=%d", gain, ok && status == 1, status);
            }
            configureOutput = NO;
            if (PlaySettings.shared.hapticsEndfieldPCM) prepareStream();
            else if (!fastPoll) pollProbe();
            return YES;
        }
        if (streamTimer) endStream(YES);
        stopProbe(NO);
        bool removed = false;
        if (!callAudio(removeOutput, (void *[]){ &outputID }, &removed, sizeof(removed))) return NO;
        MotionLog(@"remove indexed output ok=%d", removed);
        clearOutput();
        if (!removed) return NO;
    }
    if (!wanted || now < retryAfter || PlayHapticsBridge.shared.hasActiveExternalControllerHaptics) return YES;

    int32_t index = (int32_t)player;
    uint32_t device = 0;
    if (!callAudio(deviceID, (void *[]){ &index }, &device, sizeof(device)) ||
        device != (uint32_t)index + 1) return NO;
    device |= 0x80000000u; // AKMOTION_RESIDENT_MODE, preserving the controller's ID
    void *shareSet = api.string_new("Wwise_Motion");
    if (!shareSet) return NO;
    uint64_t handle = 0;
    bool added = false;
    void *args[] = { shareSet, &device, &handle };
    atomic_store(&motionSignal, false);
    atomic_store(&ownsIndexedOutput, true);
    if (!callAudio(addOutput, args, &added, sizeof(added)) || !added || !handle || handle == UINT64_MAX) {
        clearOutput();
        MotionLog(@"indexed output rejected index=%d", index);
        return NO;
    }
    outputController = pad;
    outputIndex = index;
    outputID = handle;
    configureOutput = YES;
    MotionLog(@"added Wwise_Motion index=%d device=0x%x output=%llu", index, device, handle);
    return YES;
}

void PHStartEndfieldMotion(void) {
    NSBundle *bundle = NSBundle.mainBundle;
    if (![bundle.bundleIdentifier isEqualToString:@"com.gryphline.endfield.ios"] ||
        !PlaySettings.shared.hapticsCoreHapticsProxy || !PlaySettings.shared.hapticsEndfieldMotion) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        // Wait for the first game-created phone engine before touching Unity.
        static BOOL resolved;
        static NSUInteger attempts;
        [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
            if (!resolved) {
                if (!PHObservedPhoneEngine()) return;
                if (++attempts > 40) {
                    MotionLog(@"Unity audio API unavailable, disabling");
                    [timer invalidate];
                    return;
                }
                if (!api.domain_get) {
                    NSString *path = [bundle.privateFrameworksPath stringByAppendingPathComponent:
                                      @"UnityFramework.framework/UnityFramework"];
                    void *handle = dlopen(path.fileSystemRepresentation, RTLD_NOLOAD | RTLD_LAZY);
                    if (!handle) return;
                    BOOL available = loadAPI(handle);
                    dlclose(handle);
                    if (!available) {
                        MotionLog(@"missing Unity export, disabling");
                        [timer invalidate];
                        return;
                    }
                }
                void *domain = api.domain_get();
                if (!domain || !api.thread_current()) return;
                // Check the audio contract on each launch, including after game updates.
                if (!resolveAudio(domain) || (PlaySettings.shared.hapticsEndfieldPCM &&
                    (!probe.available || !probe.configuration || !api.object_new ||
                     !api.gchandle_new || !api.gchandle_get_target || !api.gchandle_free))) {
                    MotionLog(@"unsupported audio adapter, disabling");
                    [timer invalidate];
                    return;
                }
                resolved = YES;
                MotionLog(@"audio adapter ready");
            }
            if (!api.domain_get() || !api.thread_current() || !updateMotion()) {
                if (api.domain_get() && api.thread_current()) stopProbe(YES);
                if (streamTimer) endStream(api.domain_get() && api.thread_current());
                MotionLog(@"stopped polling after route error");
                [timer invalidate];
            }
        }];
    });
}
