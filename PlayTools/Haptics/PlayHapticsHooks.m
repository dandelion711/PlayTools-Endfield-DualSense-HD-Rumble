//
//  PlayHapticsHooks.m
//  PlayTools
//

#import <AudioToolbox/AudioToolbox.h>
#import <CoreHaptics/CoreHaptics.h>
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "NSObject+Swizzle.h"
#import "PlayLoader.h"
#import <PlayTools/PlayTools-Swift.h>

#import <stdatomic.h>

extern void PHStartEndfieldMotion(void);
extern BOOL PHOwnsEndfieldOutput(void);
extern void PHObservedMotionSignal(void);
extern BOOL PHPlayingPCM(void);
static atomic_bool observedPhoneEngine;
static char indexedMotionEngine;
BOOL PHObservedPhoneEngine(void) { return atomic_load(&observedPhoneEngine); }

static const void *kPlayImpactStyleKey = &kPlayImpactStyleKey;

static void PHSafeSwizzleInstance(Class cls, SEL origSelector, SEL newSelector) {
    if (cls == Nil) {
        return;
    }
    if (class_getInstanceMethod(cls, origSelector) == NULL ||
        class_getInstanceMethod(cls, newSelector) == NULL) {
        return;
    }
    [cls swizzleInstanceMethod:origSelector withMethod:newSelector];
}

static void PHSafeSwizzleClass(Class cls, SEL origSelector, SEL newSelector) {
    if (cls == Nil) {
        return;
    }
    if (class_getClassMethod(cls, origSelector) == NULL ||
        class_getClassMethod(cls, newSelector) == NULL) {
        return;
    }
    [cls swizzleClassMethod:origSelector withMethod:newSelector];
}

static NSInteger PHImpactStyleForGenerator(UIImpactFeedbackGenerator *generator) {
    NSNumber *stored = objc_getAssociatedObject(generator, kPlayImpactStyleKey);
    if (stored != nil) {
        return [stored integerValue];
    }
    return UIImpactFeedbackStyleMedium;
}

static void PHStoreImpactStyle(id instance, UIImpactFeedbackStyle style) {
    if (instance != nil) {
        objc_setAssociatedObject(instance, kPlayImpactStyleKey, @(style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static NSString *PHFormatError(NSError *error) {
    if (error == nil) {
        return @"nil";
    }
    return [NSString stringWithFormat:@"%@(%ld: %@)",
            error.domain, (long)error.code, error.localizedDescription];
}

static void PHLogCoreHapticsCapabilityCheck(id<CHHapticDeviceCapability> cap) {
    static int logCount = 0;
    static CFAbsoluteTime lastLogTime = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (logCount < 5 || (now - lastLogTime) >= 5.0) {
        logCount++;
        lastLogTime = now;
        [PlayHapticsBridge trace:[NSString stringWithFormat:
            @"+[CHHapticEngine capabilitiesForHardware] hardware supportsHaptics=%d supportsAudio=%d",
            cap.supportsHaptics, cap.supportsAudio]];
    }
}

static void PHRunWithUIKitHookGuard(dispatch_block_t hapticWork, dispatch_block_t callOriginal) {
    BOOL outermost = [PlayHapticsBridge enterUIKitFeedbackHook];
    @try {
        if (outermost && hapticWork != nil) {
            hapticWork();
        }
        callOriginal();
    } @finally {
        [PlayHapticsBridge leaveUIKitFeedbackHook];
    }
}

// MARK: - UIImpactFeedbackGenerator Swizzling

@interface UIImpactFeedbackGenerator (PlayHaptics)
@end

@implementation UIImpactFeedbackGenerator (PlayHaptics)

- (instancetype)ph_initWithStyle:(UIImpactFeedbackStyle)style __attribute__((objc_method_family(init))) {
    id instance = self = [self ph_initWithStyle:style];
    PHStoreImpactStyle(instance, style);
    return instance;
}

+ (instancetype)ph_feedbackGeneratorWithStyle:(UIImpactFeedbackStyle)style forView:(UIView *)view {
    id instance = [self ph_feedbackGeneratorWithStyle:style forView:view];
    PHStoreImpactStyle(instance, style);
    return instance;
}

- (void)ph_impactOccurred {
    PHRunWithUIKitHookGuard(^{
        NSInteger style = PHImpactStyleForGenerator(self);
        NSLog(@"PC-HAPTICS: UIImpactFeedbackGenerator impactOccurred (style=%ld)", (long)style);
        [[PlayHapticsBridge shared] playImpactWithStyle:style intensity:1.0f];
    }, ^{
        [self ph_impactOccurred];
    });
}

- (void)ph_impactOccurredWithIntensity:(CGFloat)intensity {
    PHRunWithUIKitHookGuard(^{
        NSInteger style = PHImpactStyleForGenerator(self);
        NSLog(@"PC-HAPTICS: UIImpactFeedbackGenerator impactOccurredWithIntensity:%.2f (style=%ld)",
              intensity, (long)style);
        [[PlayHapticsBridge shared] playImpactWithStyle:style intensity:(float)intensity];
    }, ^{
        [self ph_impactOccurredWithIntensity:intensity];
    });
}

- (void)ph_impactOccurredAtLocation:(CGPoint)location {
    PHRunWithUIKitHookGuard(^{
        NSInteger style = PHImpactStyleForGenerator(self);
        NSLog(@"PC-HAPTICS: UIImpactFeedbackGenerator impactOccurredAtLocation (style=%ld)", (long)style);
        [[PlayHapticsBridge shared] playImpactWithStyle:style intensity:1.0f];
    }, ^{
        [self ph_impactOccurredAtLocation:location];
    });
}

- (void)ph_impactOccurredWithIntensity:(CGFloat)intensity atLocation:(CGPoint)location {
    PHRunWithUIKitHookGuard(^{
        NSInteger style = PHImpactStyleForGenerator(self);
        NSLog(@"PC-HAPTICS: UIImpactFeedbackGenerator impactOccurredWithIntensity:%.2f atLocation (style=%ld)",
              intensity, (long)style);
        [[PlayHapticsBridge shared] playImpactWithStyle:style intensity:(float)intensity];
    }, ^{
        [self ph_impactOccurredWithIntensity:intensity atLocation:location];
    });
}

@end

// MARK: - UINotificationFeedbackGenerator Swizzling

@interface UINotificationFeedbackGenerator (PlayHaptics)
@end

@implementation UINotificationFeedbackGenerator (PlayHaptics)

- (void)ph_notificationOccurred:(UINotificationFeedbackType)notificationType {
    PHRunWithUIKitHookGuard(^{
        NSLog(@"PC-HAPTICS: UINotificationFeedbackGenerator notificationOccurred:%ld", (long)notificationType);
        [[PlayHapticsBridge shared] playNotificationWithType:notificationType];
    }, ^{
        [self ph_notificationOccurred:notificationType];
    });
}

- (void)ph_notificationOccurred:(UINotificationFeedbackType)notificationType atLocation:(CGPoint)location {
    PHRunWithUIKitHookGuard(^{
        NSLog(@"PC-HAPTICS: UINotificationFeedbackGenerator notificationOccurred:%ld atLocation", (long)notificationType);
        [[PlayHapticsBridge shared] playNotificationWithType:notificationType];
    }, ^{
        [self ph_notificationOccurred:notificationType atLocation:location];
    });
}

@end

// MARK: - UISelectionFeedbackGenerator Swizzling

@interface UISelectionFeedbackGenerator (PlayHaptics)
@end

@implementation UISelectionFeedbackGenerator (PlayHaptics)

- (void)ph_selectionChanged {
    PHRunWithUIKitHookGuard(^{
        NSLog(@"PC-HAPTICS: UISelectionFeedbackGenerator selectionChanged");
        [[PlayHapticsBridge shared] playSelection];
    }, ^{
        [self ph_selectionChanged];
    });
}

- (void)ph_selectionChangedAtLocation:(CGPoint)location {
    PHRunWithUIKitHookGuard(^{
        NSLog(@"PC-HAPTICS: UISelectionFeedbackGenerator selectionChangedAtLocation");
        [[PlayHapticsBridge shared] playSelection];
    }, ^{
        [self ph_selectionChangedAtLocation:location];
    });
}

@end

// MARK: - GCController / GCDeviceHaptics Coexistence & Tracing

@interface GCController (PlayHapticsTrace)
@end

@implementation GCController (PlayHapticsTrace)

- (nullable GCDeviceHaptics *)ph_haptics {
    GCDeviceHaptics *haptics = [self ph_haptics];
    if (![PlayHapticsBridge isInternalCall]) {
        static CFAbsoluteTime lastLog = 0;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if ((now - lastLog) >= 5.0) {
            lastLog = now;
            [PlayHapticsBridge trace:[NSString stringWithFormat:
                @"-[GCController(%@) haptics] -> %@ (localities=%@)",
                self.vendorName ?: @"Unknown",
                haptics != nil ? @"YES" : @"nil",
                haptics != nil ? haptics.supportedLocalities : @[]]];
        }
    }
    return haptics;
}

@end

@interface GCDeviceHaptics (PlayHaptics)
@end

@implementation GCDeviceHaptics (PlayHaptics)

- (nullable CHHapticEngine *)ph_createEngineWithLocality:(GCHapticsLocality)locality {
    // The controller factory must always receive a real engine, even when the
    // host also has a proxy for phone haptics.
    CHHapticEngine *engine;
    [PlayHapticsBridge beginInternalCall];
    @try {
        engine = [self ph_createEngineWithLocality:locality];
    } @finally {
        [PlayHapticsBridge endInternalCall];
    }
    if (![PlayHapticsBridge isInternalCall]) {
        [PlayHapticsBridge trace:[NSString stringWithFormat:
            @"external -[GCDeviceHaptics createEngineWithLocality:%@] (supported=%@) -> %@",
            locality, self.supportedLocalities, engine != nil ? @"engine" : @"nil"]];
        if (engine != nil) {
            if (PHOwnsEndfieldOutput() && (PlaySettings.shared.hapticsEndfieldPunch ||
                PlaySettings.shared.hapticsEndfieldProbe || PlaySettings.shared.hapticsEndfieldPCM) &&
                [locality isEqual:GCHapticsLocalityDefault]) {
                objc_setAssociatedObject(engine, &indexedMotionEngine, [PlayMotionCycle new], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            [[PlayHapticsBridge shared] registerExternalControllerEngine:engine];
        }
    }
    return engine;
}

@end

// MARK: - CoreHaptics Pattern, Capability, and Engine Hooks

@interface CHHapticPattern (PlayHapticsProxy)
@end

@implementation CHHapticPattern (PlayHapticsProxy)

- (nullable instancetype)ph_initWithEvents:(NSArray<CHHapticEvent *> *)events
                                parameters:(NSArray<CHHapticDynamicParameter *> *)parameters
                                     error:(NSError **)outError __attribute__((objc_method_family(init))) {
    id instance = self = [self ph_initWithEvents:events parameters:parameters error:outError];
    if (instance != nil) {
        [PlayCoreHapticsSupport storePatternMetadataOn:instance
                                                events:events
                                            parameters:parameters
                                       parameterCurves:nil];
    }
    return instance;
}

- (nullable instancetype)ph_initWithEvents:(NSArray<CHHapticEvent *> *)events
                           parameterCurves:(NSArray<CHHapticParameterCurve *> *)parameterCurves
                                     error:(NSError **)outError __attribute__((objc_method_family(init))) {
    id instance = self = [self ph_initWithEvents:events parameterCurves:parameterCurves error:outError];
    if (instance != nil) {
        [PlayCoreHapticsSupport storePatternMetadataOn:instance
                                                events:events
                                            parameters:nil
                                       parameterCurves:parameterCurves];
    }
    return instance;
}

@end

@interface CHHapticEngine (PlayHapticsProbe)
@end

@implementation CHHapticEngine (PlayHapticsProbe)

+ (BOOL)ph_shouldUseCoreHapticsProxy {
    PlaySettings *settings = [PlaySettings shared];
    return [settings hapticsEnabled] &&
           [settings hapticsCoreHapticsProxy] &&
           (PHOwnsEndfieldOutput() || ![[PlayHapticsBridge shared] hasActiveExternalControllerHaptics]);
}

+ (id<CHHapticDeviceCapability>)ph_capabilitiesForHardware {
    id<CHHapticDeviceCapability> cap = [self ph_capabilitiesForHardware];
    if (![PlayHapticsBridge isInternalCall]) {
        PHLogCoreHapticsCapabilityCheck(cap);
        if ([self ph_shouldUseCoreHapticsProxy]) {
            return [PlayCoreHapticsSupport makeHardwareCapabilityProxyWrapping:cap];
        }
    }
    return cap;
}

- (nullable instancetype)ph_initAndReturnError:(NSError **)error __attribute__((objc_method_family(init))) {
    BOOL internal = [PlayHapticsBridge isInternalCall];
    if (!internal && [CHHapticEngine ph_shouldUseCoreHapticsProxy]) {
        if (error != NULL) {
            *error = nil;
        }
        atomic_store(&observedPhoneEngine, true);
        id proxy = [PlayCoreHapticsSupport makeProxyEngine];
        [PlayHapticsBridge trace:@"-[CHHapticEngine initAndReturnError:] -> proxied to controller"];
        return proxy;
    }
    NSError *localError = nil;
    id engine = self = [self ph_initAndReturnError:&localError];
    if (!internal) {
        [PlayHapticsBridge trace:[NSString stringWithFormat:
            @"-[CHHapticEngine initAndReturnError:] -> %@ (err=%@)",
            engine != nil ? @"engine" : @"nil", PHFormatError(localError)]];
    }
    if (error != NULL) {
        *error = localError;
    }
    return engine;
}

- (nullable instancetype)ph_initWithAudioSession:(id)audioSession error:(NSError **)error __attribute__((objc_method_family(init))) {
    BOOL internal = [PlayHapticsBridge isInternalCall];
    if (!internal && [CHHapticEngine ph_shouldUseCoreHapticsProxy]) {
        if (error != NULL) {
            *error = nil;
        }
        atomic_store(&observedPhoneEngine, true);
        id proxy = [PlayCoreHapticsSupport makeProxyEngine];
        [PlayHapticsBridge trace:@"-[CHHapticEngine initWithAudioSession:error:] -> proxied to controller"];
        return proxy;
    }
    NSError *localError = nil;
    id engine = self = [self ph_initWithAudioSession:audioSession error:&localError];
    if (!internal) {
        [PlayHapticsBridge trace:[NSString stringWithFormat:
            @"-[CHHapticEngine initWithAudioSession:error:] -> %@ (err=%@)",
            engine != nil ? @"engine" : @"nil", PHFormatError(localError)]];
    }
    if (error != NULL) {
        *error = localError;
    }
    return engine;
}

- (BOOL)ph_startAndReturnError:(NSError **)outError {
    NSError *localError = nil;
    BOOL started = [self ph_startAndReturnError:&localError];
    if (![PlayHapticsBridge isInternalCall]) {
        [PlayHapticsBridge trace:[NSString stringWithFormat:
            @"external -[CHHapticEngine startAndReturnError:] -> %d (err=%@)",
            started, PHFormatError(localError)]];
    }
    if (outError != NULL) {
        *outError = localError;
    }
    return started;
}

- (void)ph_startWithCompletionHandler:(CHHapticCompletionHandler)completionHandler {
    BOOL internal = [PlayHapticsBridge isInternalCall];
    if (internal) {
        [self ph_startWithCompletionHandler:completionHandler];
        return;
    }
    [self ph_startWithCompletionHandler:^(NSError * _Nullable error) {
        [PlayHapticsBridge trace:[@"native start error=" stringByAppendingString:PHFormatError(error)]];
        if (completionHandler != nil) {
            completionHandler(error);
        }
    }];
}

- (void)ph_stopWithCompletionHandler:(CHHapticCompletionHandler)completionHandler {
    BOOL internal = [PlayHapticsBridge isInternalCall];
    if (!internal) {
        [[PlayHapticsBridge shared] unregisterExternalControllerEngine:self];
    }
    PlayMotionCycle *cycle = objc_getAssociatedObject(self, &indexedMotionEngine);
    [cycle finish];
    [self ph_stopWithCompletionHandler:^(NSError * _Nullable error) {
        if (!internal) {
            [PlayHapticsBridge trace:[@"native stop error=" stringByAppendingString:PHFormatError(error)]];
        }
        if (completionHandler != nil) {
            completionHandler(error);
        }
    }];
}

- (CHHapticAudioResourceID)ph_registerAudioResource:(NSURL *)resourceURL
                                            options:(NSDictionary *)options
                                              error:(NSError **)outError {
    NSError *localError = nil;
    CHHapticAudioResourceID resID = [self ph_registerAudioResource:resourceURL options:options error:&localError];
    if (![PlayHapticsBridge isInternalCall]) {
        NSLog(@"PC-HAPTICS: external -[CHHapticEngine registerAudioResource:%@] -> id=%lu (err=%@)",
              resourceURL.lastPathComponent, (unsigned long)resID, PHFormatError(localError));
    }
    if (outError != NULL) {
        *outError = localError;
    }
    return resID;
}

- (void)ph_notifyWhenPlayersFinished:(CHHapticEngineFinishedHandler)handler {
    PlayMotionCycle *cycle = objc_getAssociatedObject(self, &indexedMotionEngine);
    __weak CHHapticEngine *engine = self;
    if (cycle && [cycle deferWhilePlaying:^{
        [engine ph_notifyWhenPlayersFinished:handler];
    }]) return;
    [self ph_notifyWhenPlayersFinished:handler];
}

- (nullable id<CHHapticPatternPlayer>)ph_createPlayerWithPattern:(CHHapticPattern *)pattern
                                                            error:(NSError **)outError {
    NSError *localError = nil;
    id<CHHapticPatternPlayer> player = [self ph_createPlayerWithPattern:pattern error:&localError];
    if (![PlayHapticsBridge isInternalCall]) {
        if (player == nil) {
            [PlayHapticsBridge trace:[NSString stringWithFormat:
                @"external createPlayerWithPattern(%@) FAILED err=%@",
                [PlayCoreHapticsSupport describePattern:pattern], PHFormatError(localError)]];
        } else if (PHOwnsEndfieldOutput() && objc_getAssociatedObject(self, &indexedMotionEngine)) {
            player = [PlayCoreHapticsSupport wrapMotionPlayer:player pattern:pattern
                                                       shape:PlaySettings.shared.hapticsEndfieldPunch
                                               onFirstSignal:^{ PHObservedMotionSignal(); }
                                                   pcmActive:^BOOL{ return PHPlayingPCM(); }
                                                       cycle:objc_getAssociatedObject(self, &indexedMotionEngine)];
        } else {
            player = [PlayCoreHapticsSupport wrapExternalPlayerForLogging:player pattern:pattern];
        }
    }
    if (outError != NULL) {
        *outError = localError;
    }
    return player;
}

- (nullable id<CHHapticAdvancedPatternPlayer>)ph_createAdvancedPlayerWithPattern:(CHHapticPattern *)pattern
                                                                            error:(NSError **)outError {
    NSError *localError = nil;
    id<CHHapticAdvancedPatternPlayer> player = [self ph_createAdvancedPlayerWithPattern:pattern error:&localError];
    if (![PlayHapticsBridge isInternalCall]) {
        if (player == nil) {
            [PlayHapticsBridge trace:[NSString stringWithFormat:
                @"external createAdvancedPlayerWithPattern(%@) FAILED err=%@",
                [PlayCoreHapticsSupport describePattern:pattern], PHFormatError(localError)]];
        } else {
            player = [PlayCoreHapticsSupport wrapExternalPlayerForLogging:player pattern:pattern];
        }
    }
    if (outError != NULL) {
        *outError = localError;
    }
    return player;
}

- (BOOL)ph_playPatternFromURL:(NSURL *)fileURL error:(NSError **)outError {
    NSError *localError = nil;
    BOOL ok = [self ph_playPatternFromURL:fileURL error:&localError];
    if (![PlayHapticsBridge isInternalCall]) {
        NSLog(@"PC-HAPTICS: external -[CHHapticEngine playPatternFromURL:%@] -> %d (err=%@)",
              fileURL.lastPathComponent, ok, PHFormatError(localError));
    }
    if (outError != NULL) {
        *outError = localError;
    }
    return ok;
}

- (BOOL)ph_playPatternFromData:(NSData *)data error:(NSError **)outError {
    NSError *localError = nil;
    BOOL ok = [self ph_playPatternFromData:data error:&localError];
    if (![PlayHapticsBridge isInternalCall]) {
        NSLog(@"PC-HAPTICS: external -[CHHapticEngine playPatternFromData:(%lu bytes)] -> %d (err=%@)",
              (unsigned long)data.length, ok, PHFormatError(localError));
    }
    if (outError != NULL) {
        *outError = localError;
    }
    return ok;
}

@end

// MARK: - AudioToolbox Legacy Vibration Interposition

static void pt_AudioServicesPlaySystemSound(SystemSoundID inSystemSoundID) {
    if (inSystemSoundID == kSystemSoundID_Vibrate) {
        BOOL handled = [[PlayHapticsBridge shared] playLegacyVibrateWithCompletion:nil];
        NSLog(@"PC-HAPTICS: AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) handled=%d", handled);
        if (handled) {
            return;
        }
    }
    AudioServicesPlaySystemSound(inSystemSoundID);
}

static void pt_AudioServicesPlayAlertSound(SystemSoundID inSystemSoundID) {
    if (inSystemSoundID == kSystemSoundID_Vibrate) {
        BOOL handled = [[PlayHapticsBridge shared] playLegacyVibrateWithCompletion:nil];
        NSLog(@"PC-HAPTICS: AudioServicesPlayAlertSound(kSystemSoundID_Vibrate) handled=%d", handled);
        if (handled) {
            return;
        }
    }
    AudioServicesPlayAlertSound(inSystemSoundID);
}

static void pt_AudioServicesPlaySystemSoundWithCompletion(SystemSoundID inSystemSoundID,
                                                          void (^__nullable inCompletionBlock)(void)) {
    if (inSystemSoundID == kSystemSoundID_Vibrate) {
        BOOL handled = [[PlayHapticsBridge shared] playLegacyVibrateWithCompletion:inCompletionBlock];
        NSLog(@"PC-HAPTICS: AudioServicesPlaySystemSoundWithCompletion(kSystemSoundID_Vibrate) handled=%d", handled);
        if (handled) {
            return;
        }
    }
    AudioServicesPlaySystemSoundWithCompletion(inSystemSoundID, inCompletionBlock);
}

static void pt_AudioServicesPlayAlertSoundWithCompletion(SystemSoundID inSystemSoundID,
                                                         void (^__nullable inCompletionBlock)(void)) {
    if (inSystemSoundID == kSystemSoundID_Vibrate) {
        BOOL handled = [[PlayHapticsBridge shared] playLegacyVibrateWithCompletion:inCompletionBlock];
        NSLog(@"PC-HAPTICS: AudioServicesPlayAlertSoundWithCompletion(kSystemSoundID_Vibrate) handled=%d", handled);
        if (handled) {
            return;
        }
    }
    AudioServicesPlayAlertSoundWithCompletion(inSystemSoundID, inCompletionBlock);
}

DYLD_INTERPOSE(pt_AudioServicesPlaySystemSound, AudioServicesPlaySystemSound)
DYLD_INTERPOSE(pt_AudioServicesPlayAlertSound, AudioServicesPlayAlertSound)
DYLD_INTERPOSE(pt_AudioServicesPlaySystemSoundWithCompletion, AudioServicesPlaySystemSoundWithCompletion)
DYLD_INTERPOSE(pt_AudioServicesPlayAlertSoundWithCompletion, AudioServicesPlayAlertSoundWithCompletion)

// MARK: - Loader

__attribute__((visibility("hidden")))
@interface PlayHapticsLoader : NSObject
@end

@implementation PlayHapticsLoader

+ (void)load {
    if (![[PlaySettings shared] hapticsEnabled]) {
        return;
    }

    PHStartEndfieldMotion();

    Class impactClass = objc_getClass("UIImpactFeedbackGenerator");
    PHSafeSwizzleInstance(impactClass, @selector(initWithStyle:), @selector(ph_initWithStyle:));
    PHSafeSwizzleInstance(impactClass, @selector(impactOccurred), @selector(ph_impactOccurred));
    PHSafeSwizzleInstance(impactClass,
                          @selector(impactOccurredWithIntensity:),
                          @selector(ph_impactOccurredWithIntensity:));

    Class notificationClass = objc_getClass("UINotificationFeedbackGenerator");
    PHSafeSwizzleInstance(notificationClass, @selector(notificationOccurred:), @selector(ph_notificationOccurred:));

    Class selectionClass = objc_getClass("UISelectionFeedbackGenerator");
    PHSafeSwizzleInstance(selectionClass, @selector(selectionChanged), @selector(ph_selectionChanged));

    if (@available(iOS 17.5, *)) {
        PHSafeSwizzleClass(impactClass,
                           @selector(feedbackGeneratorWithStyle:forView:),
                           @selector(ph_feedbackGeneratorWithStyle:forView:));
        PHSafeSwizzleInstance(impactClass,
                              @selector(impactOccurredAtLocation:),
                              @selector(ph_impactOccurredAtLocation:));
        PHSafeSwizzleInstance(impactClass,
                              @selector(impactOccurredWithIntensity:atLocation:),
                              @selector(ph_impactOccurredWithIntensity:atLocation:));
        PHSafeSwizzleInstance(notificationClass,
                              @selector(notificationOccurred:atLocation:),
                              @selector(ph_notificationOccurred:atLocation:));
        PHSafeSwizzleInstance(selectionClass,
                              @selector(selectionChangedAtLocation:),
                              @selector(ph_selectionChangedAtLocation:));
    }

    Class gcControllerClass = objc_getClass("GCController");
    PHSafeSwizzleInstance(gcControllerClass,
                          @selector(haptics),
                          @selector(ph_haptics));

    Class deviceHapticsClass = objc_getClass("GCDeviceHaptics");
    PHSafeSwizzleInstance(deviceHapticsClass,
                          @selector(createEngineWithLocality:),
                          @selector(ph_createEngineWithLocality:));

    Class chPatternClass = objc_getClass("CHHapticPattern");
    PHSafeSwizzleInstance(chPatternClass,
                          @selector(initWithEvents:parameters:error:),
                          @selector(ph_initWithEvents:parameters:error:));
    PHSafeSwizzleInstance(chPatternClass,
                          @selector(initWithEvents:parameterCurves:error:),
                          @selector(ph_initWithEvents:parameterCurves:error:));

    Class chEngineClass = objc_getClass("CHHapticEngine");
    PHSafeSwizzleClass(chEngineClass,
                       @selector(capabilitiesForHardware),
                       @selector(ph_capabilitiesForHardware));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(initAndReturnError:),
                          @selector(ph_initAndReturnError:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(initWithAudioSession:error:),
                          @selector(ph_initWithAudioSession:error:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(startAndReturnError:),
                          @selector(ph_startAndReturnError:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(startWithCompletionHandler:),
                          @selector(ph_startWithCompletionHandler:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(stopWithCompletionHandler:),
                          @selector(ph_stopWithCompletionHandler:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(registerAudioResource:options:error:),
                          @selector(ph_registerAudioResource:options:error:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(notifyWhenPlayersFinished:),
                          @selector(ph_notifyWhenPlayersFinished:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(createPlayerWithPattern:error:),
                          @selector(ph_createPlayerWithPattern:error:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(createAdvancedPlayerWithPattern:error:),
                          @selector(ph_createAdvancedPlayerWithPattern:error:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(playPatternFromURL:error:),
                          @selector(ph_playPatternFromURL:error:));
    PHSafeSwizzleInstance(chEngineClass,
                          @selector(playPatternFromData:error:),
                          @selector(ph_playPatternFromData:error:));
}

@end
