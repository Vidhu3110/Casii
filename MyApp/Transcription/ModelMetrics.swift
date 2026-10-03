import Darwin
import Foundation
import os

/// On-device performance of each transcription model: load time, peak
/// memory and seconds of compute per minute of audio. The accurate model was
/// built for Mac batch use, so these numbers decide whether it's viable here.
nonisolated struct ModelMetrics: Codable, Sendable {
    var model: String
    var loadSeconds: Double?
    var peakMemoryMB: Double = 0
    var runs = 0
    var audioSeconds: Double = 0
    var computeSeconds: Double = 0
    var lastSecondsPerMinute: Double?
    var updatedAt = Date.now

    /// Compute time per minute of audio; under 60 means faster than real time.
    var secondsPerMinute: Double? {
        audioSeconds > 0 ? computeSeconds / (audioSeconds / 60) : nil
    }
}

nonisolated enum ModelMetricsStore {
    private static let logger = Logger(subsystem: "AllDayRecorder", category: "ModelMetrics")
    private static let lock = NSLock()
    private static let key = "modelMetrics"

    static func all() -> [ModelMetrics] {
        lock.withLock { load().values.sorted { $0.model < $1.model } }
    }

    static func recordLoad(model: String, seconds: Double, memoryMB: Double) {
        update(model) { metrics in
            metrics.loadSeconds = seconds
            metrics.peakMemoryMB = max(metrics.peakMemoryMB, memoryMB)
        }
        logger.info("\(model, privacy: .public) loaded in \(seconds, format: .fixed(precision: 1))s, footprint \(memoryMB, format: .fixed(precision: 0)) MB")
    }

    static func recordRun(model: String, audioSeconds: Double, computeSeconds: Double, peakMemoryMB: Double) {
        let perMinute = audioSeconds > 0 ? computeSeconds / (audioSeconds / 60) : 0
        update(model) { metrics in
            metrics.runs += 1
            metrics.audioSeconds += audioSeconds
            metrics.computeSeconds += computeSeconds
            metrics.peakMemoryMB = max(metrics.peakMemoryMB, peakMemoryMB)
            metrics.lastSecondsPerMinute = perMinute
        }
        logger.info("\(model, privacy: .public): \(audioSeconds, format: .fixed(precision: 1))s audio in \(computeSeconds, format: .fixed(precision: 1))s (\(perMinute, format: .fixed(precision: 1)) s/min), peak \(peakMemoryMB, format: .fixed(precision: 0)) MB")
    }

    private static func update(_ model: String, _ change: (inout ModelMetrics) -> Void) {
        lock.withLock {
            var all = load()
            var metrics = all[model] ?? ModelMetrics(model: model)
            change(&metrics)
            metrics.updatedAt = .now
            all[model] = metrics
            if let data = try? JSONEncoder().encode(all) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private static func load() -> [String: ModelMetrics] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: ModelMetrics].self, from: data)) ?? [:]
    }
}

/// Samples the app's memory footprint (what iOS uses for jetsam decisions)
/// while a piece of work runs, and reports the peak.
nonisolated enum MemoryProbe {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Runs `work` on the caller's actor, so non-Sendable results such as a
    /// loaded WhisperKit pipeline never cross an isolation boundary.
    static func measurePeak<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> T
    ) async rethrows -> (value: T, peakMB: Double) {
        let peak = OSAllocatedUnfairLock(initialState: footprintMB())
        let sampler = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let now = footprintMB()
                peak.withLock { $0 = max($0, now) }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { sampler.cancel() }
        let value = try await work()
        let final = footprintMB()
        return (value, peak.withLock { max($0, final) })
    }
}
