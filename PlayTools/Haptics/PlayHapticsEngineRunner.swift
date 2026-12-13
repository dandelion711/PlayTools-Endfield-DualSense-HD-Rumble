//
//  PlayHapticsEngineRunner.swift
//  PlayTools
//

import CoreHaptics
import Foundation
import GameController

enum HapticOutputError: Error {
    case background, nativeOutput, noController, engineUnavailable, invalidated, patternUnavailable
}

/// Manages a single controller's `CHHapticEngine` lifecycle, reset/stop recovery, and playback.
final class PlayHapticsEngineRunner {
    private let controller: GCController
    private let stateLock = NSLock()
    private let queue: DispatchQueue

    private var engine: CHHapticEngine?
    private var isEngineRunning = false
    private var isInvalidated = false

    init(controller: GCController, queue: DispatchQueue) {
        self.controller = controller
        self.queue = queue
    }

    var matchesController: GCController { controller }

    /// Stops and permanently detaches this runner from creating or starting new engines.
    func invalidate() {
        stateLock.lock()
        isInvalidated = true
        let engineToStop = engine
        engine = nil
        isEngineRunning = false
        stateLock.unlock()

        stopEngineAsync(engineToStop)
    }

    /// Stops any active engine when the app backgrounds, keeping the runner reusable on resume.
    func suspend() {
        stateLock.lock()
        let engineToStop = engine
        engine = nil
        isEngineRunning = false
        stateLock.unlock()

        stopEngineAsync(engineToStop)
    }

    /// Plays `pattern` on the controller's `CHHapticEngine`, lazily creating and starting it if needed.
    func play(_ pattern: CHHapticPattern) {
        do {
            let targetEngine = try runningEngine()
            let player = try PlayHapticsBridge.withInternalCall {
                try targetEngine.makePlayer(with: pattern)
            }
            try PlayHapticsBridge.withInternalCall {
                try player.start(atTime: CHHapticTimeImmediate)
            }
        } catch {
            PlayHapticsBridge.trace("synthetic playback failed \(error)")
        }
    }

    func runningEngine() throws -> CHHapticEngine {
        guard let target = obtainEngine() else { throw HapticOutputError.engineUnavailable }
        try ensureStarted(target)
        return target
    }

    private func obtainEngine() -> CHHapticEngine? {
        stateLock.lock()
        if isInvalidated {
            stateLock.unlock()
            return nil
        }
        if let existing = engine {
            stateLock.unlock()
            return existing
        }
        stateLock.unlock()

        guard let haptics = controller.haptics,
              let created = PlayHapticsBridge.withInternalCall({ haptics.createEngine(withLocality: .default) }) else {
            return nil
        }
        PlayHapticsBridge.trace("controller engine created locality=default")
        configureHandlers(for: created)

        stateLock.lock()
        if isInvalidated {
            stateLock.unlock()
            stopEngineAsync(created)
            return nil
        }
        if let existing = engine {
            stateLock.unlock()
            stopEngineAsync(created)
            return existing
        }
        engine = created
        isEngineRunning = false
        stateLock.unlock()
        return created
    }

    private func ensureStarted(_ targetEngine: CHHapticEngine) throws {
        stateLock.lock()
        let shouldSkip = isInvalidated || engine !== targetEngine
        let alreadyRunning = !shouldSkip && isEngineRunning
        stateLock.unlock()
        if shouldSkip { throw HapticOutputError.invalidated }
        if alreadyRunning { return }

        do {
            try PlayHapticsBridge.withInternalCall { try targetEngine.start() }
            stateLock.lock()
            let valid = !isInvalidated && engine === targetEngine
            if valid { isEngineRunning = true }
            stateLock.unlock()
            guard valid else { throw HapticOutputError.invalidated }
            PlayHapticsBridge.trace("controller engine started")
        } catch {
            PlayHapticsBridge.trace("controller engine start failed \(error)")
            throw error
        }
    }

    private func stopEngineAsync(_ targetEngine: CHHapticEngine?) {
        guard let targetEngine else { return }
        queue.async {
            PlayHapticsBridge.withInternalCall {
                targetEngine.stop(completionHandler: nil)
            }
        }
    }

    private func configureHandlers(for targetEngine: CHHapticEngine) {
        targetEngine.resetHandler = { [weak self, weak targetEngine] in
            guard let self, let targetEngine else { return }
            self.queue.async {
                self.handleReset(targetEngine)
            }
        }

        targetEngine.stoppedHandler = { [weak self, weak targetEngine] reason in
            guard let self, let targetEngine else { return }
            self.stateLock.lock()
            if self.engine === targetEngine {
                self.isEngineRunning = false
                self.engine = nil
            }
            self.stateLock.unlock()
            PlayHapticsBridge.trace("controller engine stopped reason=\(reason.rawValue)")
        }
    }

    private func handleReset(_ targetEngine: CHHapticEngine) {
        stateLock.lock()
        if engine === targetEngine {
            engine = nil
            isEngineRunning = false
        }
        stateLock.unlock()
        PlayHapticsBridge.trace("controller reset, rebuild players on next use")
    }
}
