import Foundation
import UIKit

/// Decides whether heavy work (transcription, LLM) may run right now.
/// When the phone is hot, work waits for it to cool, charger or not:
/// charging heats the battery, and running the models on top of it is the
/// hottest the phone gets. In Low Power Mode, work waits for the charger.
nonisolated final class PowerGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var isCharging = false
    private var observers: [NSObjectProtocol] = []

    /// Called whenever conditions change, so queued work can resume.
    var onChange: (@Sendable () -> Void)?

    @MainActor
    func start() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshBatteryState()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshBatteryState() }
                self?.onChange?()
            },
            center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                self?.onChange?()
            },
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.onChange?()
            }
        ]
    }

    @MainActor
    private func refreshBatteryState() {
        let state = UIDevice.current.batteryState
        lock.withLock { isCharging = state == .charging || state == .full }
    }

    var isChargingNow: Bool {
        lock.withLock { isCharging }
    }

    var allowsLiveProcessing: Bool {
        blockingReason == nil
    }

    /// Nice-to-have work (the rolling live note) runs only while the phone
    /// is cool; the conversation's note is still written when it ends.
    var allowsOptionalWork: Bool {
        allowsLiveProcessing && ProcessInfo.processInfo.thermalState == .nominal
    }

    /// Serious or worse: stop adding heat, even on the charger.
    static var isHot: Bool {
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    /// Why work is paused, for the diagnostics screen; nil when it may run.
    var blockingReason: String? {
        let info = ProcessInfo.processInfo
        if info.thermalState == .critical {
            return String(localized: "Phone is very hot — waiting for it to cool")
        }
        if info.thermalState == .serious {
            return String(localized: "Phone is warm — waiting for it to cool")
        }
        if isChargingNow {
            return nil
        }
        if info.isLowPowerModeEnabled {
            return String(localized: "Low Power Mode — waiting for the charger")
        }
        return nil
    }
}
