import CoreHaptics
import Foundation

/// Endfield 1.7.2's Apple sink submits two successive 256-frame peaks per
/// 512-frame buffer at 48 kHz. Work in sample order, never timer/arrival time.
struct EndfieldEnvelope {
    private var baseline: Float = 0
    private var accent: Float = 0
    private(set) var active = 0
    private(set) var clipped = 0

    mutating func next(_ input: Float, gain: Float) -> (level: Float, sharpness: Float) {
        let peak = input.isFinite ? min(1, max(0, input)) : 0
        guard peak > 0 else {
            baseline = 0
            accent = 0
            return (0, 0)
        }
        active += 1
        if peak >= 0.999 { clipped += 1 }

        // Compare with a ~19 ms moving average. Hold each rising edge briefly
        // (~15 ms decay), so peaks stay legible across Bluetooth updates.
        let edge = max(0, peak - baseline)
        baseline += 0.24 * (peak - baseline)
        accent = max(edge, accent * 0.70)
        let attack = min(1, 1.65 * accent)
        let body = peak * (0.60 - 0.25 * peak)
        let level = body + (1 - body) * min(attack, peak * 1.8)
        return (min(1, max(0, gain * level)), 0.60 * attack - 0.15 * peak)
    }

    mutating func shape(_ parameters: [CHHapticDynamicParameter], gain: Float) -> [CHHapticDynamicParameter] {
        guard parameters.allSatisfy({ $0.parameterID == .hapticIntensityControl }) else { return parameters }
        var result: [CHHapticDynamicParameter] = []
        result.reserveCapacity(parameters.count * 2)
        for control in parameters {
            let value = next(control.value, gain: gain)
            result.append(CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                                   value: value.level, relativeTime: control.relativeTime))
            result.append(CHHapticDynamicParameter(parameterID: .hapticSharpnessControl,
                                                   value: value.sharpness, relativeTime: control.relativeTime))
        }
        return result
    }
}
