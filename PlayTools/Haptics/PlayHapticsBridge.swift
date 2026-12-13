//
//  PlayHapticsBridge.swift
//  PlayTools
//

import CoreHaptics
import Foundation
import GameController
import OSLog
import UIKit

/// Centralized coordinator that routes intercepted iOS haptic/vibration calls to
/// a connected `GCController`'s `GCDeviceHaptics` actuators.
@objcMembers
public final class PlayHapticsBridge: NSObject {
    public static let shared = PlayHapticsBridge()

    private static let internalCallDepthKey = "io.playcover.PlayTools.haptics.internalCallDepth"
    private static let uikitHookDepthKey = "io.playcover.PlayTools.haptics.uikitHookDepth"
    private static let selectionCooldownSeconds: CFTimeInterval = 0.015
    private static let traceLog = OSLog(subsystem: "io.playcover.PlayTools", category: "Haptics")
    private static let traceFileQueue = DispatchQueue(label: "io.playcover.PlayTools.haptics.tracefile", qos: .utility)
    private static var traceFileInitialized = false

    @objc public static func trace(_ message: String) {
        let line = String(format: "PC-HAPTICS: t=%.3f %@", ProcessInfo.processInfo.systemUptime, message)
        os_log("%{public}@", log: traceLog, type: .default, line)

        traceFileQueue.async {
            guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
                return
            }
            let fileURL = caches.appendingPathComponent("pc_haptics.log")
            if !traceFileInitialized {
                traceFileInitialized = true
                try? FileManager.default.removeItem(at: fileURL)
            }
            let entry = String(format: "%.3f %@\n", CFAbsoluteTimeGetCurrent(), line)
            guard let data = entry.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: fileURL.path),
               let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    private let stateLock = NSLock()
    private let hapticQueue = DispatchQueue(label: "io.playcover.PlayTools.haptics", qos: .userInteractive)
    private let completionQueue = DispatchQueue(
        label: "io.playcover.PlayTools.haptics.completion",
        qos: .userInitiated
    )

    private var isInitialized = false
    private var isAppActive = true
    private var activeRunner: PlayHapticsEngineRunner?
    private var externalEngines = NSHashTable<CHHapticEngine>.weakObjects()
    private var lastSelectionTime: CFTimeInterval = 0
    private var observerTokens: [NSObjectProtocol] = []

    private var enabledOverride: Bool?
    private var intensityOverride: Float?
    private var minPulseMsOverride: Int?

    public override init() {
        super.init()
    }

    deinit {
        let center = NotificationCenter.default
        for token in observerTokens {
            center.removeObserver(token)
        }
    }

    // MARK: - Lifecycle

    /// Idempotently registers controller and app lifecycle observers and scans already-connected controllers.
    public func initialize() {
        stateLock.lock()
        if isInitialized {
            stateLock.unlock()
            return
        }
        isInitialized = true
        stateLock.unlock()

        let center = NotificationCenter.default
        let tokens: [NSObjectProtocol] = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: nil) { [weak self] _ in
                self?.refreshActiveController()
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: nil) { [weak self] note in
                self?.handleControllerDisconnected(note.object as? GCController)
            },
            center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.handleWillResignActive()
            },
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.handleDidBecomeActive()
            }
        ]

        stateLock.lock()
        observerTokens = tokens
        stateLock.unlock()
        let config = currentConfig()
        Self.trace(String(
            format: "phase1 initialized (enabled=%@, proxy=%@, intensity=%.2f, minPulseMs=%d)",
            config.enabled ? "YES" : "NO",
            PlaySettings.shared.hapticsCoreHapticsProxy ? "YES" : "NO",
            config.intensityMultiplier,
            config.minPulseMs
        ))
        refreshActiveController()
    }

    /// Tracks an engine created directly by the host app via `GCDeviceHaptics.createEngine(withLocality:)`
    /// so synthetic UIKit/AudioToolbox forwarding yields instead of fighting over the same hardware actuator.
    public func registerExternalControllerEngine(_ externalEngine: CHHapticEngine) {
        stateLock.lock()
        externalEngines.add(externalEngine)
        stateLock.unlock()
        Self.trace("native controller engine registered, yielding proxy")
    }

    /// Removes a previously tracked external controller engine when it stops.
    public func unregisterExternalControllerEngine(_ externalEngine: CHHapticEngine) {
        stateLock.lock()
        externalEngines.remove(externalEngine)
        let remaining = externalEngines.count
        stateLock.unlock()
        Self.trace("native controller engine stopped remaining=\(remaining)")
    }

    /// Overrides settings in unit/harness tests without modifying persisted `.plist` files.
    @objc public func setConfigurationOverrides(enabled: Bool, intensity: Float, minPulseMs: Int) {
        stateLock.lock()
        enabledOverride = enabled
        intensityOverride = intensity
        minPulseMsOverride = minPulseMs
        stateLock.unlock()
    }

    /// Clears test configuration overrides so settings revert to `PlaySettings.shared`.
    @objc public func clearConfigurationOverrides() {
        stateLock.lock()
        enabledOverride = nil
        intensityOverride = nil
        minPulseMsOverride = nil
        stateLock.unlock()
    }

    public var hasRumbleCapableController: Bool {
        stateLock.lock()
        let available = activeRunner?.matchesController.haptics != nil
        stateLock.unlock()
        return available
    }

    public var hasActiveExternalControllerHaptics: Bool {
        stateLock.lock()
        let active = !externalEngines.allObjects.isEmpty
        stateLock.unlock()
        return active
    }

    var canForwardToController: Bool {
        stateLock.lock()
        let ready = isAppActive && activeRunner?.matchesController.haptics != nil && externalEngines.allObjects.isEmpty
        stateLock.unlock()
        return ready
    }

    public func refreshActiveController() {
        let candidate = selectRumbleController()
        var previousRunner: PlayHapticsEngineRunner?

        stateLock.lock()
        if activeRunner?.matchesController !== candidate {
            previousRunner = activeRunner
            activeRunner = candidate.map { PlayHapticsEngineRunner(controller: $0, queue: hapticQueue) }
            if let candidate {
                let localities = candidate.haptics?.supportedLocalities
                    .map(\.rawValue)
                    .sorted()
                    .joined(separator: ",") ?? "none"
                Self.trace(String(
                    format: "active controller -> %@ (haptics=YES, localities=[%@])",
                    candidate.vendorName ?? "Unknown",
                    localities
                ))
            } else {
                Self.trace("no rumble-capable controller active")
            }
        }
        stateLock.unlock()

        previousRunner?.invalidate()
    }

    // MARK: - Internal Helpers (Used by Pattern Builder Extension)

    func currentConfig() -> HapticsPlaybackConfig {
        stateLock.lock()
        let enabled = enabledOverride ?? PlaySettings.shared.hapticsEnabled
        let rawIntensity = intensityOverride ?? PlaySettings.shared.hapticsIntensity
        let rawMinPulse = minPulseMsOverride ?? PlaySettings.shared.hapticsMinPulseMs
        stateLock.unlock()

        return HapticsPlaybackConfig(
            enabled: enabled,
            intensityMultiplier: max(0.0, min(1.5, rawIntensity)),
            minPulseMs: max(0, min(200, rawMinPulse))
        )
    }

    func shouldEmitSelectionTick() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        let ready = isAppActive && activeRunner?.matchesController.haptics != nil && externalEngines.allObjects.isEmpty
        let allowed = ready && (now - lastSelectionTime) >= Self.selectionCooldownSeconds
        if allowed {
            lastSelectionTime = now
        }
        stateLock.unlock()
        return allowed
    }

    func scheduleCompletion(after delay: DispatchTimeInterval, _ completion: @escaping () -> Void) {
        completionQueue.asyncAfter(deadline: .now() + delay, execute: completion)
    }

    func enqueueSegments(_ segments: [HapticsPulseSegment], config overrideConfig: HapticsPlaybackConfig? = nil) {
        let config = overrideConfig ?? currentConfig()
        guard config.enabled, config.intensityMultiplier > 0.0 else { return }

        stateLock.lock()
        let runner = isAppActive && externalEngines.allObjects.isEmpty ? activeRunner : nil
        stateLock.unlock()
        guard let runner else { return }

        hapticQueue.async {
            if let pattern = PlayHapticsPatternBuilder.buildPattern(from: segments, config: config) {
                runner.play(pattern)
            }
        }
    }

    func controllerEngine() throws -> CHHapticEngine {
        stateLock.lock()
        let runner = activeRunner
        let foreground = isAppActive
        let external = !externalEngines.allObjects.isEmpty
        stateLock.unlock()
        guard foreground else { throw HapticOutputError.background }
        guard !external else { throw HapticOutputError.nativeOutput }
        guard let runner else { throw HapticOutputError.noController }
        return try runner.runningEngine()
    }

    // MARK: - Private Controller & App State

    private func handleControllerDisconnected(_ controller: GCController?) {
        var previousRunner: PlayHapticsEngineRunner?
        stateLock.lock()
        if controller == nil || activeRunner?.matchesController === controller {
            previousRunner = activeRunner
            activeRunner = nil
        }
        if GCController.controllers().allSatisfy({ $0.haptics == nil }) {
            externalEngines.removeAllObjects()
        }
        stateLock.unlock()

        previousRunner?.invalidate()
        refreshActiveController()
    }

    private func handleWillResignActive() {
        stateLock.lock()
        isAppActive = false
        Self.trace("background")
        let runner = activeRunner
        stateLock.unlock()
        runner?.suspend()
    }

    private func handleDidBecomeActive() {
        stateLock.lock()
        isAppActive = true
        Self.trace("foreground")
        stateLock.unlock()
        refreshActiveController()
    }

    private func selectRumbleController() -> GCController? {
        if let current = GCController.current, current.haptics != nil {
            return current
        }
        return GCController.controllers().first(where: { $0.haptics != nil })
    }
}

// MARK: - Reentrancy Guards

extension PlayHapticsBridge {
    /// Thread-local flag indicating the current thread is executing an internal
    /// `CoreHaptics` / `GCDeviceHaptics` call owned by `PlayHapticsBridge`.
    @objc public static var isInternalCall: Bool {
        (Thread.current.threadDictionary[internalCallDepthKey] as? Int ?? 0) > 0
    }

    /// Executes `work` while marking the current thread as inside an internal haptics call.
    public static func withInternalCall<T>(_ work: () throws -> T) rethrows -> T {
        beginInternalCall()
        defer { endInternalCall() }
        return try work()
    }

    @objc public static func beginInternalCall() {
        adjustThreadCounter(key: internalCallDepthKey, delta: 1)
    }

    @objc public static func endInternalCall() {
        adjustThreadCounter(key: internalCallDepthKey, delta: -1)
    }

    /// Enters the thread-local UIKit feedback hook guard.
    /// Returns `true` if this call is the outermost UIKit feedback entry on the current thread.
    @objc public static func enterUIKitFeedbackHook() -> Bool {
        adjustThreadCounter(key: uikitHookDepthKey, delta: 1) == 0
    }

    /// Exits the thread-local UIKit feedback hook guard.
    @objc public static func leaveUIKitFeedbackHook() {
        adjustThreadCounter(key: uikitHookDepthKey, delta: -1)
    }

    @discardableResult
    private static func adjustThreadCounter(key: String, delta: Int) -> Int {
        let dict = Thread.current.threadDictionary
        let previous = dict[key] as? Int ?? 0
        let next = max(0, previous + delta)
        if next == 0 {
            dict.removeObject(forKey: key)
        } else {
            dict[key] = next
        }
        return previous
    }
}
