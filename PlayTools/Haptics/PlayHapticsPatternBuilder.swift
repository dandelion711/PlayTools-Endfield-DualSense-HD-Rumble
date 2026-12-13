//
//  PlayHapticsPatternBuilder.swift
//  PlayTools
//

import CoreHaptics
import Foundation
import UIKit

struct HapticsPulseSegment {
    let relativeTimeMs: Int
    let durationMs: Int
    let intensity: Float
    let sharpness: Float
}

struct HapticsPlaybackConfig {
    let enabled: Bool
    let intensityMultiplier: Float
    let minPulseMs: Int
}

/// Maps UIKit feedback and legacy vibration calls into ERM-compensated CoreHaptics patterns.
enum PlayHapticsPatternBuilder {
    static let legacyVibrateDurationMs = 400
    static let legacyVibrateIntensity: Float = 0.8
    static let legacyVibrateSharpness: Float = 0.4

    static func impactSegments(style: Int, callerIntensity: Float) -> [HapticsPulseSegment] {
        let clampedCaller = max(0.0, min(1.0, callerIntensity))
        guard clampedCaller > 0.0 else { return [] }

        let baseIntensity: Float
        let sharpness: Float
        let durationMs: Int

        switch UIImpactFeedbackGenerator.FeedbackStyle(rawValue: style) {
        case .light, .soft:
            baseIntensity = 0.35
            sharpness = 0.3
            durationMs = 30
        case .heavy, .rigid:
            baseIntensity = 0.95
            sharpness = 0.8
            durationMs = 55
        default: // .medium or unknown
            baseIntensity = 0.65
            sharpness = 0.5
            durationMs = 40
        }

        return [
            HapticsPulseSegment(
                relativeTimeMs: 0,
                durationMs: durationMs,
                intensity: baseIntensity * clampedCaller,
                sharpness: sharpness
            )
        ]
    }

    static func notificationSegments(type: Int) -> [HapticsPulseSegment] {
        switch UINotificationFeedbackGenerator.FeedbackType(rawValue: type) {
        case .warning:
            return [
                HapticsPulseSegment(relativeTimeMs: 0, durationMs: 60, intensity: 0.75, sharpness: 0.4),
                HapticsPulseSegment(relativeTimeMs: 160, durationMs: 60, intensity: 0.50, sharpness: 0.4)
            ]
        case .error:
            return [
                HapticsPulseSegment(relativeTimeMs: 0, durationMs: 50, intensity: 0.90, sharpness: 0.8),
                HapticsPulseSegment(relativeTimeMs: 110, durationMs: 50, intensity: 0.90, sharpness: 0.8),
                HapticsPulseSegment(relativeTimeMs: 220, durationMs: 50, intensity: 0.70, sharpness: 0.8)
            ]
        default: // .success
            return [
                HapticsPulseSegment(relativeTimeMs: 0, durationMs: 35, intensity: 0.50, sharpness: 0.6),
                HapticsPulseSegment(relativeTimeMs: 115, durationMs: 50, intensity: 0.85, sharpness: 0.6)
            ]
        }
    }

    static func selectionSegments() -> [HapticsPulseSegment] {
        [HapticsPulseSegment(relativeTimeMs: 0, durationMs: 20, intensity: 0.25, sharpness: 0.6)]
    }

    static func legacyVibrateSegments() -> [HapticsPulseSegment] {
        [
            HapticsPulseSegment(
                relativeTimeMs: 0,
                durationMs: legacyVibrateDurationMs,
                intensity: legacyVibrateIntensity,
                sharpness: legacyVibrateSharpness
            )
        ]
    }

    static func buildPattern(from segments: [HapticsPulseSegment], config: HapticsPlaybackConfig) -> CHHapticPattern? {
        var events: [CHHapticEvent] = []
        var nextMinimumStartMs = 0

        for segment in segments {
            let scaledIntensity = max(0.0, min(1.0, segment.intensity * config.intensityMultiplier))
            guard scaledIntensity > 0.0 else { continue }

            let effectiveDurationMs = max(segment.durationMs, config.minPulseMs)
            // Keep multi-pulse notifications separated even when ERM duration floor stretches earlier pulses.
            let startMs = max(segment.relativeTimeMs, nextMinimumStartMs)
            nextMinimumStartMs = startMs + effectiveDurationMs + 20

            let parameters = [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: scaledIntensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: max(0.0, min(1.0, segment.sharpness)))
            ]

            let event: CHHapticEvent
            if effectiveDurationMs > 0 {
                event = CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: parameters,
                    relativeTime: TimeInterval(startMs) / 1000.0,
                    duration: TimeInterval(effectiveDurationMs) / 1000.0
                )
            } else {
                event = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: parameters,
                    relativeTime: TimeInterval(startMs) / 1000.0
                )
            }
            events.append(event)
        }

        guard !events.isEmpty else { return nil }
        return try? CHHapticPattern(events: events, parameters: [])
    }
}

extension PlayHapticsBridge {
    /// Plays a UIKit impact event mapped from `UIImpactFeedbackGenerator.FeedbackStyle`.
    @objc public func playImpact(style: Int, intensity: Float) {
        let segments = PlayHapticsPatternBuilder.impactSegments(style: style, callerIntensity: intensity)
        if !segments.isEmpty {
            enqueueSegments(segments)
        }
    }

    /// Plays a UIKit notification pattern mapped from `UINotificationFeedbackGenerator.FeedbackType`.
    @objc public func playNotification(type: Int) {
        enqueueSegments(PlayHapticsPatternBuilder.notificationSegments(type: type))
    }

    /// Plays a subtle UIKit selection tick, rate-limited against rapid scroll spam.
    @objc public func playSelection() {
        let config = currentConfig()
        guard config.enabled, config.intensityMultiplier > 0.0, shouldEmitSelectionTick() else { return }
        enqueueSegments(PlayHapticsPatternBuilder.selectionSegments(), config: config)
    }

    /// Plays a legacy `kSystemSoundID_Vibrate` (~400 ms) rumble pulse if controller forwarding is active.
    /// Returns `true` if handled by the bridge (including scheduling `completion`), or `false` if the
    /// caller should fall back to the original AudioToolbox implementation.
    @objc @discardableResult
    public func playLegacyVibrate(completion: (() -> Void)? = nil) -> Bool {
        let config = currentConfig()
        guard config.enabled, canForwardToController else { return false }

        if config.intensityMultiplier > 0 {
            enqueueSegments(PlayHapticsPatternBuilder.legacyVibrateSegments(), config: config)
        }

        if let completion {
            let delay = DispatchTimeInterval.milliseconds(PlayHapticsPatternBuilder.legacyVibrateDurationMs)
            scheduleCompletion(after: delay, completion)
        }
        return true
    }
}
