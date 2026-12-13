//
//  PlayCoreHapticsProxy.swift
//  PlayTools
//
//  Tier 1 CoreHaptics (CHHapticEngine) proxy & Step 0 instrumentation.
//  Forwards hapticTransient / hapticContinuous patterns and live sendParameters /
//  scheduleParameterCurve updates (preserving both intensity and sharpness) to a
//  connected controller's GCDeviceHaptics engine via standard CHHapticPatternPlayer,
//  while yielding dynamically whenever the app opens GCDeviceHaptics directly.
//

import CoreHaptics
import Foundation
import ObjectiveC

// MARK: - Rate-Limited Diagnostic Logger

private final class HapticsTraceLimiter {
    private let lock = NSLock()
    private var count = 0
    private var lastLogTime: CFAbsoluteTime = 0
    private let intervalSeconds: CFTimeInterval

    init(intervalSeconds: CFTimeInterval = 1.0) {
        self.intervalSeconds = intervalSeconds
    }

    func shouldLog() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        defer { lock.unlock() }
        if count < 10 || (now - lastLogTime) >= intervalSeconds {
            count += 1
            lastLogTime = now
            return true
        }
        return false
    }
}

// MARK: - Objective-C Support & Metadata Storage

@objcMembers
public final class PlayCoreHapticsSupport: NSObject {
    private static var patternEventsKey: UInt8 = 0
    private static var patternParametersKey: UInt8 = 0
    private static var patternCurvesKey: UInt8 = 0

    private static let traceLimiter = HapticsTraceLimiter(intervalSeconds: 1.0)

    /// Stores original events and dynamic parameters on a `CHHapticPattern` for inspection
    /// and intensity/duration scaling.
    @objc public static func storePatternMetadata(
        on pattern: CHHapticPattern,
        events: [CHHapticEvent]?,
        parameters: [CHHapticDynamicParameter]?,
        parameterCurves: [CHHapticParameterCurve]?
    ) {
        if let events {
            objc_setAssociatedObject(pattern, &patternEventsKey, events, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        }
        if let parameters {
            objc_setAssociatedObject(pattern, &patternParametersKey, parameters, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        }
        if let parameterCurves {
            objc_setAssociatedObject(pattern, &patternCurvesKey, parameterCurves, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        }
    }

    static func storedMetadata(
        for pattern: CHHapticPattern
    ) -> (events: [CHHapticEvent]?, parameters: [CHHapticDynamicParameter]?, curves: [CHHapticParameterCurve]?) {
        let events = objc_getAssociatedObject(pattern, &patternEventsKey) as? [CHHapticEvent]
        let params = objc_getAssociatedObject(pattern, &patternParametersKey) as? [CHHapticDynamicParameter]
        let curves = objc_getAssociatedObject(pattern, &patternCurvesKey) as? [CHHapticParameterCurve]
        return (events, params, curves)
    }

    @objc(makeHardwareCapabilityProxyWrapping:)
    public static func makeHardwareCapabilityProxy(
        wrapping original: CHHapticDeviceCapability?
    ) -> CHHapticDeviceCapability {
        PlayHapticDeviceCapability(wrapping: original)
    }

    @objc public static func makeProxyEngine() -> AnyObject {
        PlayCoreHapticsProxyEngine()
    }

    @objc public static func describePattern(_ pattern: CHHapticPattern) -> String {
        PlayHapticPatternTranslator.describe(pattern)
    }

    @objc public static func wrapMotionPlayer(
        _ player: AnyObject, pattern: CHHapticPattern, shape: Bool, onFirstSignal: @escaping () -> Void,
        pcmActive: @escaping () -> Bool = { false }, cycle: PlayMotionCycle = PlayMotionCycle()
    ) -> AnyObject {
        guard let events = storedMetadata(for: pattern).events, events.count == 1,
              events[0].type == .hapticContinuous, events[0].duration == 30 else {
            return wrapExternalPlayerForLogging(player, pattern: pattern)
        }
        PlayHapticsBridge.trace("Wwise resident player shape=\(shape) waiting for signal")
        let wrapper = PlayLoggingPatternPlayer(wrapping: player, motion: shape ? EndfieldEnvelope() : nil)
        wrapper.onFirstSignal = onFirstSignal
        wrapper.pcmActive = pcmActive
        wrapper.cycle = cycle
        return wrapper
    }

    @objc public static func wrapExternalPlayerForLogging(
        _ player: AnyObject,
        pattern: CHHapticPattern
    ) -> AnyObject {
        if traceLimiter.shouldLog() {
            PlayHapticsBridge.trace("external player created (\(PlayHapticPatternTranslator.describe(pattern)))")
        }
        return PlayLoggingPatternPlayer(wrapping: player)
    }
}

// MARK: - Pattern Translator & Inspector

enum PlayHapticPatternTranslator {
    static func describe(_ pattern: CHHapticPattern) -> String {
        let metadata = PlayCoreHapticsSupport.storedMetadata(for: pattern)
        if let events = metadata.events {
            return summarize(events: events, duration: pattern.duration)
        }
        if let dict = try? pattern.exportDictionary(),
           let rawItems = dict[.pattern] as? [[CHHapticPattern.Key: Any]] {
            let parsed = parseDictionaryItems(rawItems)
            return summarize(events: parsed.events, duration: pattern.duration)
        }
        return String(format: "duration=%.3fs (opaque)", pattern.duration)
    }

    private static func summarize(events: [CHHapticEvent], duration: TimeInterval) -> String {
        var counts: [String: Int] = [:]
        for event in events {
            counts[event.type.rawValue, default: 0] += 1
        }
        let breakdown = counts.sorted(by: { $0.key < $1.key })
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ", ")
        let durText = duration.isFinite ? String(format: "%.3fs", duration) : "infinite"
        return "duration=\(durText) [\(breakdown.isEmpty ? "empty" : breakdown)]"
    }

    /// Extracts haptic-only events (`hapticContinuous`, `hapticTransient`), preserving
    /// `GCHapticDurationInfinite`, `hapticIntensityControl`, and `hapticSharpnessControl`.
    static func translateHapticOnly(
        _ pattern: CHHapticPattern,
        config: HapticsPlaybackConfig,
        stretchContinuousToInfinite: Bool = false
    ) -> CHHapticPattern? {
        let metadata = PlayCoreHapticsSupport.storedMetadata(for: pattern)
        if let events = metadata.events {
            let hapticEvents = filterAndScaleEvents(
                events,
                config: config,
                stretchContinuousToInfinite: stretchContinuousToInfinite
            )
            return buildPattern(
                events: hapticEvents,
                parameters: metadata.parameters,
                curves: metadata.curves
            )
        }

        guard let dict = try? pattern.exportDictionary(),
              let rawItems = dict[.pattern] as? [[CHHapticPattern.Key: Any]] else {
            return nil
        }

        let parsed = parseDictionaryItems(rawItems)
        let hapticEvents = filterAndScaleEvents(
            parsed.events,
            config: config,
            stretchContinuousToInfinite: stretchContinuousToInfinite
        )
        return buildPattern(
            events: hapticEvents,
            parameters: parsed.parameters,
            curves: parsed.curves
        )
    }

    private static func filterAndScaleEvents(
        _ events: [CHHapticEvent],
        config: HapticsPlaybackConfig,
        stretchContinuousToInfinite: Bool
    ) -> [CHHapticEvent] {
        let minPulseSec = TimeInterval(config.minPulseMs) / 1000.0
        var output: [CHHapticEvent] = []

        for event in events {
            switch event.type {
            case .hapticContinuous:
                let scaledParams = scaleEventParameters(event.eventParameters, multiplier: config.intensityMultiplier)
                let duration: TimeInterval
                if stretchContinuousToInfinite || !event.duration.isFinite {
                    // Pass GCHapticDurationInfinite / infinite carriers through untouched.
                    duration = TimeInterval(Float.infinity)
                } else if event.duration > 0 {
                    duration = max(event.duration, minPulseSec)
                } else {
                    duration = 0.0
                }
                output.append(CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: scaledParams,
                    relativeTime: event.relativeTime,
                    duration: duration
                ))
            case .hapticTransient:
                let scaledParams = scaleEventParameters(event.eventParameters, multiplier: config.intensityMultiplier)
                output.append(CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: scaledParams,
                    relativeTime: event.relativeTime,
                    duration: event.duration
                ))
            default:
                // Ignore audioCustom / audioContinuous: controllers do not play CoreHaptics speaker audio.
                continue
            }
        }
        return output
    }

    private static func buildPattern(
        events: [CHHapticEvent],
        parameters: [CHHapticDynamicParameter]?,
        curves: [CHHapticParameterCurve]?
    ) -> CHHapticPattern? {
        guard !events.isEmpty else { return nil }
        // Dynamic intensity multiplies event intensity. The event already carries
        // the user's attenuation. Preserve the shape and timing of the envelope.
        if let curves, !curves.isEmpty {
            return try? CHHapticPattern(events: events, parameterCurves: curves)
        }
        return try? CHHapticPattern(events: events, parameters: parameters ?? [])
    }

    private static func scaleEventParameters(
        _ parameters: [CHHapticEventParameter],
        multiplier: Float
    ) -> [CHHapticEventParameter] {
        guard multiplier != 1.0 else { return parameters }
        var hasIntensity = false
        var scaled = parameters.map { param -> CHHapticEventParameter in
            if param.parameterID == .hapticIntensity {
                hasIntensity = true
                return CHHapticEventParameter(
                    parameterID: .hapticIntensity,
                    value: max(0.0, min(1.0, param.value * multiplier))
                )
            }
            return param
        }
        if !hasIntensity && multiplier < 1.0 {
            scaled.append(CHHapticEventParameter(parameterID: .hapticIntensity, value: max(0.0, multiplier)))
        }
        return scaled
    }

    private static func parseDictionaryItems(
        _ items: [[CHHapticPattern.Key: Any]]
    ) -> (
        events: [CHHapticEvent],
        parameters: [CHHapticDynamicParameter],
        curves: [CHHapticParameterCurve]
    ) {
        var events: [CHHapticEvent] = []
        var parameters: [CHHapticDynamicParameter] = []
        var curves: [CHHapticParameterCurve] = []

        for item in items {
            if let eventDict = item[.event] as? [CHHapticPattern.Key: Any],
               let rawType = eventDict[.eventType] as? String {
                let type = CHHapticEvent.EventType(rawValue: rawType)
                let time = (eventDict[.time] as? NSNumber)?.doubleValue ?? 0.0
                let duration = (eventDict[.eventDuration] as? NSNumber)?.doubleValue ?? 0.0
                let rawParams = eventDict[.eventParameters] as? [[CHHapticPattern.Key: Any]] ?? []
                let eventParams: [CHHapticEventParameter] = rawParams.compactMap { dict in
                    guard let rawID = dict[.parameterID] as? String,
                          let val = (dict[.parameterValue] as? NSNumber)?.floatValue else { return nil }
                    return CHHapticEventParameter(
                        parameterID: CHHapticEvent.ParameterID(rawValue: rawID),
                        value: val
                    )
                }
                events.append(CHHapticEvent(
                    eventType: type,
                    parameters: eventParams,
                    relativeTime: time,
                    duration: duration
                ))
            } else if let paramDict = item[.parameter] as? [CHHapticPattern.Key: Any],
                      let rawID = paramDict[.parameterID] as? String,
                      let val = (paramDict[.parameterValue] as? NSNumber)?.floatValue {
                let time = (paramDict[.time] as? NSNumber)?.doubleValue ?? 0.0
                parameters.append(CHHapticDynamicParameter(
                    parameterID: CHHapticDynamicParameter.ID(rawValue: rawID),
                    value: val,
                    relativeTime: time
                ))
            } else if let curveDict = item[.parameterCurve] as? [CHHapticPattern.Key: Any],
                      let rawID = curveDict[.parameterID] as? String,
                      let rawPoints = curveDict[.parameterCurveControlPoints] as? [[CHHapticPattern.Key: Any]] {
                let time = (curveDict[.time] as? NSNumber)?.doubleValue ?? 0.0
                let controlPoints: [CHHapticParameterCurve.ControlPoint] = rawPoints.compactMap { pt in
                    guard let ptTime = (pt[.time] as? NSNumber)?.doubleValue,
                          let ptVal = (pt[.parameterValue] as? NSNumber)?.floatValue else { return nil }
                    return CHHapticParameterCurve.ControlPoint(relativeTime: ptTime, value: ptVal)
                }
                curves.append(CHHapticParameterCurve(
                    parameterID: CHHapticDynamicParameter.ID(rawValue: rawID),
                    controlPoints: controlPoints,
                    relativeTime: time
                ))
            }
        }
        return (events, parameters, curves)
    }
}

// MARK: - Capability Proxy

private final class PlayHapticParameterAttributes: NSObject, CHHapticParameterAttributes {
    let minValue: Float
    let maxValue: Float
    let defaultValue: Float

    init(minValue: Float, maxValue: Float, defaultValue: Float) {
        self.minValue = minValue
        self.maxValue = maxValue
        self.defaultValue = defaultValue
        super.init()
    }
}

private final class PlayHapticDeviceCapability: NSObject, CHHapticDeviceCapability {
    private let original: CHHapticDeviceCapability?

    init(wrapping original: CHHapticDeviceCapability?) {
        self.original = original
        super.init()
    }

    var supportsHaptics: Bool { true }
    // Keep audio disabled so callers do not treat the proxy as a speaker audio engine.
    var supportsAudio: Bool { false }

    func attributes(
        forEventParameter inParameter: CHHapticEvent.ParameterID,
        eventType type: CHHapticEvent.EventType
    ) throws -> CHHapticParameterAttributes {
        if let original, let attrs = try? original.attributes(forEventParameter: inParameter, eventType: type) {
            return attrs
        }
        return Self.defaultAttributes(forRawID: inParameter.rawValue)
    }

    func attributes(forDynamicParameter inParameter: CHHapticDynamicParameter.ID) throws -> CHHapticParameterAttributes {
        if let original, let attrs = try? original.attributes(forDynamicParameter: inParameter) {
            return attrs
        }
        return Self.defaultAttributes(forRawID: inParameter.rawValue)
    }

    private static func defaultAttributes(forRawID rawID: String) -> CHHapticParameterAttributes {
        switch rawID {
        case CHHapticDynamicParameter.ID.hapticSharpnessControl.rawValue:
            return PlayHapticParameterAttributes(minValue: -1.0, maxValue: 1.0, defaultValue: 0.0)
        case CHHapticEvent.ParameterID.hapticSharpness.rawValue:
            return PlayHapticParameterAttributes(minValue: 0.0, maxValue: 1.0, defaultValue: 0.5)
        default:
            return PlayHapticParameterAttributes(minValue: 0.0, maxValue: 1.0, defaultValue: 1.0)
        }
    }
}

// MARK: - Proxy CHHapticEngine & Standard Player Wrapper

@objcMembers
final class PlayCoreHapticsProxyEngine: NSObject {
    private let startTimestamp = ProcessInfo.processInfo.systemUptime
    private var nextResourceID: CHHapticAudioResourceID = 1
    private let traceLimiter = HapticsTraceLimiter(intervalSeconds: 1.0)

    var stoppedHandler: CHHapticEngine.StoppedHandler = { _ in }
    var resetHandler: CHHapticEngine.ResetHandler = {}
    var playsHapticsOnly = false
    var playsAudioOnly = false
    var isMutedForAudio = false
    var isMutedForHaptics = false
    @objc(isAutoShutdownEnabled)
    var isAutoShutdownEnabled = false

    var currentTime: TimeInterval {
        ProcessInfo.processInfo.systemUptime - startTimestamp
    }

    override func isKind(of aClass: AnyClass) -> Bool {
        aClass == CHHapticEngine.self || super.isKind(of: aClass)
    }

    private let state = NSLock()
    private let players = NSHashTable<PlayCoreHapticsProxyPlayer>.weakObjects()
    private var notificationID = 0
    private let label = String(UUID().uuidString.prefix(8))

    private func prepare() throws {
        do {
            _ = try PlayHapticsBridge.shared.controllerEngine()
            PlayHapticsBridge.trace("engine \(label) ready")
        } catch HapticOutputError.noController, HapticOutputError.nativeOutput {
            // A mode switch may also start the phone engine before the indexed output closes.
            // Wwise can open its resident output before the first GC connection
            // notification. Keep the virtual output alive and retry on player use.
            PlayHapticsBridge.trace("engine \(label) awaiting controller")
        } catch {
            PlayHapticsBridge.trace("engine \(label) start failed \(error)")
            throw error
        }
    }

    @objc(startWithCompletionHandler:)
    func start(completionHandler: ((Error?) -> Void)?) {
        do {
            try prepare()
            completionHandler?(nil)
        } catch {
            completionHandler?(error)
        }
    }

    @objc(startAndReturnError:)
    func startAndReturnError() throws {
        try prepare()
    }

    @objc(stopWithCompletionHandler:)
    func stop(completionHandler: ((Error?) -> Void)?) {
        state.lock()
        notificationID &+= 1
        let owned = players.allObjects
        state.unlock()
        PlayHapticsBridge.trace("engine \(label) stop players=\(owned.count)")
        // The hardware engine also serves UIKit. Stop only our own players.
        var failure: Error?
        for player in owned {
            do { try player.cancel() } catch { failure = error }
        }
        completionHandler?(failure)
    }

    @objc(notifyWhenPlayersFinished:)
    func notifyWhenPlayersFinished(_ finishedHandler: @escaping (Error?) -> CHHapticEngine.FinishedAction) {
        state.lock()
        notificationID &+= 1
        let token = notificationID
        let owned = players.allObjects
        state.unlock()
        let engine = owned.compactMap { $0.playingEngine }.first
        let finish: CHHapticEngine.FinishedHandler = { [weak self] error in
            guard let self else { return .leaveEngineRunning }
            self.state.lock()
            let current = self.notificationID == token
            self.state.unlock()
            // Wwise replaces the handler during teardown. Never call the stale block.
            guard current else { return .leaveEngineRunning }
            PlayHapticsBridge.trace("engine \(self.label) players finished error=\(String(describing: error))")
            if finishedHandler(error) == .stopEngine {
                self.stop(completionHandler: nil)
            }
            return .leaveEngineRunning
        }
        if let engine {
            PlayHapticsBridge.withInternalCall {
                engine.notifyWhenPlayersFinished(finishedHandler: finish)
            }
        } else {
            DispatchQueue.global(qos: .userInitiated).async { _ = finish(nil) }
        }
    }

    @objc(registerAudioResource:options:error:)
    func registerAudioResource(
        _ resourceURL: URL,
        options: [AnyHashable: Any],
        error outError: NSErrorPointer
    ) -> CHHapticAudioResourceID {
        let assigned = nextResourceID
        nextResourceID += 1
        outError?.pointee = nil
        NSLog("PC-HAPTICS: proxy registerAudioResource(%@) -> id=%ld (ignored for controller)",
              resourceURL.lastPathComponent, assigned)
        return assigned
    }

    @objc(unregisterAudioResource:error:)
    func unregisterAudioResource(_ resourceID: CHHapticAudioResourceID) throws {}

    @objc(createPlayerWithPattern:error:)
    func createPlayer(with pattern: CHHapticPattern) throws -> CHHapticPatternPlayer {
        makeProxyPlayer(for: pattern, apiName: "createPlayer")
    }

    @objc(createAdvancedPlayerWithPattern:error:)
    func createAdvancedPlayer(with pattern: CHHapticPattern) throws -> CHHapticAdvancedPatternPlayer {
        makeProxyPlayer(for: pattern, apiName: "createAdvancedPlayer")
    }

    @objc(playPatternFromURL:error:)
    func playPattern(from url: URL) throws {
        let pattern: CHHapticPattern
        if #available(iOS 16.0, *) {
            pattern = try CHHapticPattern(contentsOf: url)
        } else {
            let data = try Data(contentsOf: url)
            guard let dict = try JSONSerialization.jsonObject(with: data) as? [CHHapticPattern.Key: Any] else {
                throw NSError(domain: "com.apple.CoreHaptics", code: -4804, userInfo: nil)
            }
            pattern = try CHHapticPattern(dictionary: dict)
        }
        let player = makeProxyPlayer(for: pattern, apiName: "playPatternFromURL")
        try player.start(atTime: CHHapticTimeImmediate)
    }

    @objc(playPatternFromData:error:)
    func playPattern(from data: Data) throws {
        guard let dict = try JSONSerialization.jsonObject(with: data) as? [CHHapticPattern.Key: Any] else {
            throw NSError(domain: "com.apple.CoreHaptics", code: -4804, userInfo: nil)
        }
        let pattern = try CHHapticPattern(dictionary: dict)
        let player = makeProxyPlayer(for: pattern, apiName: "playPatternFromData")
        try player.start(atTime: CHHapticTimeImmediate)
    }

    private func makeProxyPlayer(for pattern: CHHapticPattern, apiName: String) -> PlayCoreHapticsProxyPlayer {
        if traceLimiter.shouldLog() {
            PlayHapticsBridge.trace("engine \(label) \(apiName)(\(PlayHapticPatternTranslator.describe(pattern)))")
        }
        let config = PlayHapticsBridge.shared.currentConfig()
        let activeSource: CHHapticPattern?
        if isMutedForHaptics || playsAudioOnly || !config.enabled || config.intensityMultiplier <= 0 {
            activeSource = nil
        } else {
            activeSource = pattern
        }
        let player = PlayCoreHapticsProxyPlayer(sourcePattern: activeSource, engineID: label)
        state.lock()
        players.add(player)
        state.unlock()
        return player
    }
}

/// Backs both `createPlayer` and `createAdvancedPlayer` with a standard `CHHapticPatternPlayer`
/// on `GCDeviceHaptics`, emulating `loopEnabled`, `pause`, `resume`, `cancel`, and `isMuted`
/// while yielding dynamically if an external `GCDeviceHaptics` engine becomes active.
private final class PlayCoreHapticsProxyPlayer: NSObject, CHHapticAdvancedPatternPlayer {
    private let sourcePattern: CHHapticPattern?
    private let label: String
    private let lock = NSRecursiveLock()
    private var backingPlayer: CHHapticPatternPlayer?
    private weak var backingEngine: CHHapticEngine?
    private var backingBuiltForLoop = false
    private var loopTimer: DispatchSourceTimer?
    private var isPaused = false
    private var isPlaying = false
    private var starts = 0
    private var batches = 0
    private var nonzero = 0
    private var delivered = 0
    private var peak: Float = 0
    private let diagnostics = HapticsTraceLimiter(intervalSeconds: 1.0)
    private let failures = HapticsTraceLimiter(intervalSeconds: 1.0)

    var playingEngine: CHHapticEngine? {
        lock.lock()
        defer { lock.unlock() }
        return isPlaying ? backingEngine : nil
    }

    var loopEnabled = false
    var loopEnd: TimeInterval = 0
    var playbackRate: Float = 1.0
    var isMuted = false {
        didSet {
            if isMuted {
                try? stop(atTime: CHHapticTimeImmediate)
            }
        }
    }
    var completionHandler: CHHapticAdvancedPatternPlayerCompletionHandler = { _ in }

    init(sourcePattern: CHHapticPattern?, engineID: String) {
        self.sourcePattern = sourcePattern
        label = engineID + "/" + UUID().uuidString.prefix(6)
        super.init()
    }

    deinit {
        cancelLoopTimer()
    }

    private var summary: String {
        "starts=\(starts) batches=\(batches) nonzero=\(nonzero) peak=\(peak) delivered=\(delivered)"
    }

    private func forward(_ operation: String, _ body: (CHHapticPatternPlayer) throws -> Void) throws {
        guard !isMuted, let sourcePattern else {
            if failures.shouldLog() { PlayHapticsBridge.trace("\(label) \(operation) suppressed by settings") }
            return
        }
        do {
            let engine = try PlayHapticsBridge.shared.controllerEngine()
            if backingEngine !== engine || backingBuiltForLoop != loopEnabled || backingPlayer == nil {
                let restart = isPlaying && operation != "start"
                try? backingPlayer?.stop(atTime: CHHapticTimeImmediate)
                backingPlayer = nil
                isPlaying = false
                guard let translated = PlayHapticPatternTranslator.translateHapticOnly(
                    sourcePattern, config: PlayHapticsBridge.shared.currentConfig(),
                    stretchContinuousToInfinite: loopEnabled
                ) else { throw HapticOutputError.patternUnavailable }
                let player = try PlayHapticsBridge.withInternalCall { try engine.makePlayer(with: translated) }
                backingPlayer = player
                backingEngine = engine
                backingBuiltForLoop = loopEnabled
                PlayHapticsBridge.trace("\(label) backing player ready for \(operation)")
                if restart {
                    try PlayHapticsBridge.withInternalCall { try player.start(atTime: CHHapticTimeImmediate) }
                    isPlaying = true
                }
            }
            guard let player = backingPlayer else { throw HapticOutputError.invalidated }
            try PlayHapticsBridge.withInternalCall { try body(player) }
        } catch {
            if failures.shouldLog() { PlayHapticsBridge.trace("\(label) \(operation) failed \(error) \(summary)") }
            if isPlaying { try? backingPlayer?.stop(atTime: CHHapticTimeImmediate) }
            backingPlayer = nil
            isPlaying = false
            cancelLoopTimer()
            throw error
        }
    }

    private func cancelLoopTimer() {
        loopTimer?.cancel()
        loopTimer = nil
    }

    private func configureLoopTimerIfNeeded() {
        cancelLoopTimer()
        guard loopEnabled, let sourcePattern else { return }
        let finiteDuration = loopEnd > 0 ? loopEnd : sourcePattern.duration
        guard finiteDuration.isFinite && finiteDuration > 0.02 else { return }

        // Continuous events are already stretched to infinite when loopEnabled is true;
        // timer re-triggers finite patterns cleanly.
        let metadata = PlayCoreHapticsSupport.storedMetadata(for: sourcePattern)
        if let events = metadata.events, events.contains(where: { $0.type == .hapticContinuous }) {
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        let intervalMs = max(20, Int((finiteDuration * 1000.0).rounded()))
        timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.isPlaying, !self.isPaused, !self.isMuted else { return }
            try? self.forward("loop") { try $0.start(atTime: CHHapticTimeImmediate) }
        }
        loopTimer = timer
        timer.resume()
    }

    func start(atTime time: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        starts += 1
        PlayHapticsBridge.trace("\(label) start request at=\(time) \(summary)")
        try forward("start") { player in
            try player.start(atTime: time)
            isPaused = false
            isPlaying = true
            PlayHapticsBridge.trace("\(label) started")
            configureLoopTimerIfNeeded()
        }
    }

    func stop(atTime time: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        PlayHapticsBridge.trace("\(label) stop at=\(time) \(summary)")
        isPlaying = false
        cancelLoopTimer()
        try PlayHapticsBridge.withInternalCall { try backingPlayer?.stop(atTime: time) }
    }

    func sendParameters(_ parameters: [CHHapticDynamicParameter], atTime time: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        batches += 1
        var value: Float = 0
        for parameter in parameters where parameter.parameterID == .hapticIntensityControl {
            value = max(value, parameter.value)
        }
        if value > 0 { nonzero += 1 }
        peak = max(peak, value)
        let log = diagnostics.shouldLog() || (value > 0 && nonzero == 1)
        if log {
            let offset = parameters.last?.relativeTime ?? 0
            PlayHapticsBridge.trace("\(label) parameters preStart=\(!isPlaying) count=\(parameters.count) " +
                "at=\(time) lastOffset=\(offset) value=\(value) \(summary)")
        }
        guard !isPaused else { return }
        // Wwise primes its carrier with zero BEFORE calling start. Prepare the same
        // backing player for either call, including the first parameter batch.
        try forward("parameters") { player in
            try player.sendParameters(parameters, atTime: time)
            delivered += 1
            if log { PlayHapticsBridge.trace("\(label) parameters forwarded count=\(delivered)") }
        }
    }

    func scheduleParameterCurve(_ parameterCurve: CHHapticParameterCurve, atTime time: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        if diagnostics.shouldLog() {
            PlayHapticsBridge.trace("\(label) curve \(parameterCurve.parameterID) points=\(parameterCurve.controlPoints.count)")
        }
        guard !isPaused else { return }
        try forward("curve") { try $0.scheduleParameterCurve(parameterCurve, atTime: time) }
    }

    func cancel() throws {
        lock.lock()
        defer { lock.unlock() }
        cancelLoopTimer()
        let player = isPlaying ? backingPlayer : nil
        isPlaying = false
        backingPlayer = nil
        backingEngine = nil
        PlayHapticsBridge.trace("\(label) cancel \(summary)")
        try PlayHapticsBridge.withInternalCall { try player?.stop(atTime: CHHapticTimeImmediate) }
    }

    func pause(atTime time: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        isPaused = true
        try stop(atTime: time)
    }

    func resume(atTime time: TimeInterval) throws {
        try start(atTime: time)
    }

    func seek(toOffset offsetTime: TimeInterval) throws {}
}

// MARK: - Step 0 Logging Wrapper for External GCDeviceHaptics Players

// A silent native player still sends controller mode changes. While the
// dedicated PCM output is ready, keep the Wwise start/stop lifetime locally.
// Only the indexed engine's completion registration is delayed. The real
// engine delivers the callback and handles its return value after stop.
@objc public final class PlayMotionCycle: NSObject {
    private let lock = NSLock()
    private var active = false
    private var completion: (() -> Void)?

    func begin() {
        lock.lock()
        active = true
        lock.unlock()
    }

    @objc public func deferWhilePlaying(_ registration: @escaping () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if active { completion = registration }
        return active
    }

    @objc public func finish() {
        lock.lock()
        active = false
        let pending = completion
        completion = nil
        lock.unlock()
        pending?()
    }
}

private final class PlayLoggingPatternPlayer: NSObject, CHHapticAdvancedPatternPlayer {
    private let wrapped: AnyObject
    private let traceLimiter = HapticsTraceLimiter(intervalSeconds: 1.0)

    private let motionLock = NSLock()
    private var motion: EndfieldEnvelope?
    var onFirstSignal: (() -> Void)?
    var pcmActive: (() -> Bool)?
    var cycle: PlayMotionCycle?
    private var pcmOnly = false
    private var nativeRunning = false
    private var mutedForPCM = false

    init(wrapping wrapped: AnyObject, motion: EndfieldEnvelope? = nil) {
        self.motion = motion
        self.wrapped = wrapped
        super.init()
    }

    var loopEnabled: Bool {
        get { (wrapped as? CHHapticAdvancedPatternPlayer)?.loopEnabled ?? false }
        set { (wrapped as? CHHapticAdvancedPatternPlayer)?.loopEnabled = newValue }
    }

    var loopEnd: TimeInterval {
        get { (wrapped as? CHHapticAdvancedPatternPlayer)?.loopEnd ?? 0 }
        set { (wrapped as? CHHapticAdvancedPatternPlayer)?.loopEnd = newValue }
    }

    var playbackRate: Float {
        get { (wrapped as? CHHapticAdvancedPatternPlayer)?.playbackRate ?? 1.0 }
        set { (wrapped as? CHHapticAdvancedPatternPlayer)?.playbackRate = newValue }
    }

    var isMuted: Bool {
        get { (wrapped as? CHHapticAdvancedPatternPlayer)?.isMuted ?? false }
        set { (wrapped as? CHHapticAdvancedPatternPlayer)?.isMuted = newValue }
    }

    var completionHandler: CHHapticAdvancedPatternPlayerCompletionHandler {
        get { (wrapped as? CHHapticAdvancedPatternPlayer)?.completionHandler ?? { _ in } }
        set { (wrapped as? CHHapticAdvancedPatternPlayer)?.completionHandler = newValue }
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || wrapped.responds(to: aSelector)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        wrapped
    }

    func start(atTime time: TimeInterval) throws {
        if let cycle, pcmActive?() == true {
            motionLock.lock()
            pcmOnly = true
            cycle.begin()
            motionLock.unlock()
            if traceLimiter.shouldLog() { PlayHapticsBridge.trace("Wwise PCM start without native player") }
            return
        }
        try (wrapped as? CHHapticPatternPlayer)?.start(atTime: time)
        if cycle != nil {
            motionLock.lock()
            nativeRunning = true
            mutedForPCM = false
            motionLock.unlock()
        }
    }

    private func endPlayback(_ stopNative: () throws -> Void) throws {
        guard let cycle else { return try stopNative() }
        motionLock.lock()
        let stop = !pcmOnly || nativeRunning
        nativeRunning = false
        pcmOnly = false
        mutedForPCM = false
        motionLock.unlock()
        defer { cycle.finish() }
        if stop { try stopNative() }
    }

    func stop(atTime time: TimeInterval) throws {
        try endPlayback { try (wrapped as? CHHapticPatternPlayer)?.stop(atTime: time) }
    }

    private func sendZero(_ player: CHHapticPatternPlayer, at time: TimeInterval) throws {
        let zero = PlayHapticsBridge.withInternalCall {
            CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: 0, relativeTime: 0)
        }
        try player.sendParameters([zero], atTime: time)
    }

    func sendParameters(_ parameters: [CHHapticDynamicParameter], atTime time: TimeInterval) throws {
        guard let player = wrapped as? CHHapticPatternPlayer else { throw HapticOutputError.patternUnavailable }
        motionLock.lock()
        defer { motionLock.unlock() }
        if let onFirstSignal, parameters.contains(where: {
            $0.parameterID == .hapticIntensityControl && $0.value > 0
        }) {
            self.onFirstSignal = nil
            onFirstSignal()
        }
        if pcmActive?() == true && parameters.allSatisfy({ $0.parameterID == .hapticIntensityControl }) {
            // Silence a previously started fallback once. Later PCM effects
            // must never send pre-start zeros to Apple's rumble transport.
            if nativeRunning && !mutedForPCM {
                try sendZero(player, at: time)
                mutedForPCM = true
            }
            return
        }
        if pcmOnly && !nativeRunning {
            // Writer disappeared in the middle of the current Wwise effect.
            try sendZero(player, at: 0)
            try player.start(atTime: 0)
            nativeRunning = true
        }
        mutedForPCM = false
        guard var envelope = motion else {
            try player.sendParameters(parameters, atTime: time)
            if traceLimiter.shouldLog() {
                PlayHapticsBridge.trace("external player sent \(parameters.count) controls")
            }
            return
        }
        let gain = PlayHapticsBridge.shared.currentConfig().intensityMultiplier
        let shaped = PlayHapticsBridge.withInternalCall { envelope.shape(parameters, gain: gain) }
        do {
            try player.sendParameters(shaped, atTime: time)
            motion = envelope
        } catch {
            motion = nil
            PlayHapticsBridge.trace("Wwise shaping failed, reverting to original controls: \(error)")
            try player.sendParameters(parameters, atTime: time)
            return
        }
        if traceLimiter.shouldLog() {
            let level = shaped.first?.value ?? 0
            PlayHapticsBridge.trace("Wwise shaped active=\(envelope.active) clipped=\(envelope.clipped) level=\(level)")
        }
    }

    func scheduleParameterCurve(_ parameterCurve: CHHapticParameterCurve, atTime time: TimeInterval) throws {
        if traceLimiter.shouldLog() {
            NSLog(
                "PC-HAPTICS: external player scheduleParameterCurve(%@, points=%lu)",
                parameterCurve.parameterID.rawValue,
                UInt(parameterCurve.controlPoints.count)
            )
        }
        try (wrapped as? CHHapticPatternPlayer)?.scheduleParameterCurve(parameterCurve, atTime: time)
    }

    func cancel() throws {
        try endPlayback { try (wrapped as? CHHapticPatternPlayer)?.cancel() }
    }

    func pause(atTime time: TimeInterval) throws {
        try (wrapped as? CHHapticAdvancedPatternPlayer)?.pause(atTime: time)
    }

    func resume(atTime time: TimeInterval) throws {
        try (wrapped as? CHHapticAdvancedPatternPlayer)?.resume(atTime: time)
    }

    func seek(toOffset offsetTime: TimeInterval) throws {
        try (wrapped as? CHHapticAdvancedPatternPlayer)?.seek(toOffset: offsetTime)
    }
}
