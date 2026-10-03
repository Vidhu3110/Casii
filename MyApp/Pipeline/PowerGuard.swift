import Foundation
import UIKit

/// Decides whether heavy work (transcription, LLM) may run right now.
/// In Low Power Mode or when the phone is hot, work waits for the charger.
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

    /// Why work is paused, for the diagnostics screen; nil when it may run.
    var blockingReason: String? {
        let info = ProcessInfo.processInfo
        if info.thermalState == .critical {
            return String(localized: "Phone is very hot")
        }
        if isChargingNow {
            return nil
        }
        if info.isLowPowerModeEnabled {
            return String(localized: "Low Power Mode — waiting for the charger")
        }
        if info.thermalState == .serious {
            return String(localized: "Phone is warm — waiting for the charger")
        }
        return nil
    }
}
