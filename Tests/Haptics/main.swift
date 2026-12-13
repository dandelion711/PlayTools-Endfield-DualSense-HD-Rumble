// macOS smoke test. From the PlayTools repository root, run
// swiftc Tests/Haptics/main.swift PlayTools/Haptics/{EndfieldEnvelope,PlayCoreHapticsProxy,PlayHapticsEngineRunner}.swift -o /tmp/pth
// /tmp/pth [--controller]
import CoreHaptics
import Foundation
import GameController

// Replace only the UIKit-dependent host and settings in this standalone test.
struct HapticsPlaybackConfig {
    let enabled = true
    let intensityMultiplier: Float = 0.5
    let minPulseMs = 35
}

final class PlayHapticsBridge {
    static let shared = PlayHapticsBridge()
    static func trace(_ text: String) { print(text) }
    static func withInternalCall<T>(_ work: () throws -> T) rethrows -> T { try work() }
    var runner: PlayHapticsEngineRunner?
    func currentConfig() -> HapticsPlaybackConfig { HapticsPlaybackConfig() }
    func controllerEngine() throws -> CHHapticEngine {
        guard let runner else { throw HapticOutputError.noController }
        return try runner.runningEngine()
    }
}

func intensity(_ level: Float, offset: Double = 0) -> CHHapticDynamicParameter {
    CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: level, relativeTime: offset)
}

let event = CHHapticEvent(eventType: .hapticContinuous,
                          parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 1)],
                          relativeTime: 0, duration: 30)
func pattern(_ controls: [CHHapticDynamicParameter]) throws -> CHHapticPattern {
    let pattern = try CHHapticPattern(events: [event], parameters: controls)
    PlayCoreHapticsSupport.storePatternMetadata(on: pattern, events: [event],
                                               parameters: controls, parameterCurves: nil)
    return pattern
}

let translated = PlayHapticPatternTranslator.translateHapticOnly(
    try pattern([intensity(0.8, offset: 0.1)]), config: HapticsPlaybackConfig()
)!
let exported = try translated.exportDictionary()
typealias PatternEntry = [CHHapticPattern.Key: Any]
guard let items = exported[.pattern] as? [PatternEntry],
      let entry = items.compactMap({ $0[.event] as? PatternEntry }).first,
      let params = entry[.eventParameters] as? [PatternEntry],
      let control = items.compactMap({ $0[.parameter] as? PatternEntry }).first else {
    fatalError("Missing event or control in translated pattern")
}
precondition((params.first?[.parameterValue] as? NSNumber)?.floatValue == 0.5)
precondition((control[.parameterValue] as? NSNumber)?.floatValue == 0.8)

var envelope = EndfieldEnvelope()
let hit = envelope.shape([intensity(1), intensity(1, offset: 256.0 / 48_000)], gain: 1)
precondition(hit.count == 4 && hit[0].value == 1 && hit[1].parameterID == .hapticSharpnessControl)
precondition(hit[2].relativeTime == 256.0 / 48_000 && hit[3].relativeTime == hit[2].relativeTime)
for _ in 0..<30 { _ = envelope.next(1, gain: 1) }
let body = envelope.next(1, gain: 1)
precondition(abs(body.level - 0.35) < 0.001 && body.sharpness < 0)
precondition(envelope.next(0, gain: 1).level == 0)
precondition(envelope.next(1, gain: 0.5).level == 0.5)
precondition(envelope.next(.nan, gain: 1).level == 0)
precondition(envelope.next(0.05, gain: 1).level < 0.15)
precondition(envelope.next(0.9, gain: 1).level > 0.9)
precondition(envelope.next(0.9, gain: 0).level == 0)
print("PASS motion attacks, sustain, timing, retrigger, silence and gain")

let proxy = PlayCoreHapticsProxyEngine()
let player = try proxy.createPlayer(with: pattern([]))
do {
    try player.start(atTime: 0)
    fatalError("A missing controller must not produce a successful start")
} catch HapticOutputError.noController {}
print("PASS gain and missing-controller error")

// The first rumble must stay available while warming up. Simulate an active
// writer, then lose it mid-effect to ensure the same player can resume.
final class RecordingPlayer: NSObject, CHHapticPatternPlayer {
    var isMuted = false
    var sent: [Float] = []
    var starts = 0
    var stops = 0
    func start(atTime time: TimeInterval) throws { starts += 1 }
    func stop(atTime time: TimeInterval) throws { stops += 1 }
    func cancel() throws {}
    func sendParameters(_ parameters: [CHHapticDynamicParameter], atTime time: TimeInterval) throws {
        sent += parameters.map { $0.value }
    }
    func scheduleParameterCurve(_ curve: CHHapticParameterCurve, atTime time: TimeInterval) throws {}
}
let recorder = RecordingPlayer()
var online = false
var firstSignals = 0
let cycle = PlayMotionCycle()
guard let handoff = PlayCoreHapticsSupport.wrapMotionPlayer(
    recorder, pattern: try pattern([]), shape: false, onFirstSignal: { firstSignals += 1 }, pcmActive: { online }, cycle: cycle
) as? CHHapticPatternPlayer else { fatalError("No motion wrapper") }
try handoff.sendParameters([intensity(0)], atTime: 0)
try handoff.start(atTime: 0)
try handoff.sendParameters([intensity(0.6)], atTime: 0)
online = true
try handoff.sendParameters([intensity(1), intensity(0.8)], atTime: 0)
try handoff.stop(atTime: 0)
precondition(recorder.sent == [0, 0.6, 0] && recorder.starts == 1 && recorder.stops == 1)
var finishes = 0
for _ in 0..<3 {
    try handoff.sendParameters([intensity(0)], atTime: 0)
    try handoff.start(atTime: 0)
    precondition(cycle.deferWhilePlaying { finishes += 1 })
    try handoff.sendParameters([intensity(0.6)], atTime: 0)
    try handoff.stop(atTime: 0)
}
precondition(finishes == 3 && recorder.starts == 1 && recorder.stops == 1 && recorder.sent == [0, 0.6, 0])
try handoff.start(atTime: 0)
precondition(cycle.deferWhilePlaying { finishes += 1 })
online = false
try handoff.sendParameters([intensity(0.4)], atTime: 0)
try handoff.stop(atTime: 0)
precondition(firstSignals == 1 && recorder.sent == [0, 0.6, 0, 0, 0.4])
precondition(finishes == 4 && recorder.starts == 2 && recorder.stops == 2)
precondition(!cycle.deferWhilePlaying { fatalError("Deferred outside PCM playback") })
print("PASS native warmup, PCM-only lifetimes, completion and native fallback")

if CommandLine.arguments.contains("--controller") {
    _ = GCController.controllers()
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    guard let controller = GCController.controllers().first(where: { $0.haptics != nil }) else {
        throw HapticOutputError.noController
    }
    let runner = PlayHapticsEngineRunner(controller: controller, queue: .main)
    PlayHapticsBridge.shared.runner = runner
    try proxy.startAndReturnError()
    for _ in 0..<2 {
        let finished = DispatchSemaphore(value: 0)
        try player.sendParameters([intensity(0)], atTime: 0)
        try player.start(atTime: 0)
        proxy.notifyWhenPlayersFinished { error in
            precondition(error == nil)
            finished.signal()
            return .leaveEngineRunning
        }
        try player.sendParameters([intensity(0.8), intensity(0.4, offset: 0.02)], atTime: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        precondition(finished.wait(timeout: .now()) == .timedOut, "Early completion")
        try player.stop(atTime: 0)
        precondition(finished.wait(timeout: .now() + 1) == .success, "Missing completion")
        runner.suspend()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    let resident = try pattern([])
    let native = try runner.runningEngine().makePlayer(with: resident)
    var signals = 0
    guard let shaped = PlayCoreHapticsSupport.wrapMotionPlayer(
        native, pattern: resident, shape: true, onFirstSignal: { signals += 1 }
    ) as? CHHapticPatternPlayer
    else { fatalError("Missing player") }
    try shaped.sendParameters([intensity(0)], atTime: 0)
    precondition(signals == 0)
    try shaped.start(atTime: 0)
    for index in 0..<16 {
        let peak: Float = index == 15 ? 0 : 0.8
        try shaped.sendParameters([intensity(peak), intensity(peak, offset: 256.0 / 48_000)], atTime: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(512.0 / 48_000))
    }
    precondition(signals == 1)
    try shaped.stop(atTime: 0)
    print("PASS native motion player with two offset controls per buffer")
    proxy.stop { precondition($0 == nil) }
    runner.invalidate()
    print("PASS controller playback, stop, completion and engine replacement")
}
