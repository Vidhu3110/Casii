import AVFoundation
import os

/// Buffers speech frames into an AAC .m4a file. Closes the chunk after a
/// short silence or a maximum length (see `STTConfig`), so a commitment said
/// mid-monologue reaches the pipeline within about two minutes. The row is
/// inserted as `recording`; on close it becomes `pending`, or `gated` (audio
/// deleted, never transcribed) when it holds too little voiced audio.
nonisolated final class ChunkWriter: @unchecked Sendable {
    private let config = STTConfig.current
    private let logger = Logger(subsystem: "AllDayRecorder", category: "ChunkGate")

    private let database: RecordingDatabase
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    /// Called off the main thread whenever a chunk is ready for processing.
    var onChunkClosed: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var currentChunk: AudioChunk?
    private var currentFile: AVAudioFile?
    private var converter: AVAudioConverter?
    private var lastSourceFormat: AVAudioFormat?
    private var chunkDuration: TimeInterval = 0
    private var silenceDuration: TimeInterval = 0
    private var preRoll: [AVAudioPCMBuffer] = []
    private var preRollLength: TimeInterval = 0
    // Gate measurements for the open chunk.
    private var voicedDuration: TimeInterval = 0
    private var sumOfSquares: Double = 0
    private var sampleCount = 0

    init(database: RecordingDatabase) {
        self.database = database
    }

    static var directory: URL {
        let dir = RecordingDatabase.directory.appendingPathComponent("AudioChunks", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = dir
            try? mutable.setResourceValues(values)
        }
        return dir
    }

    func process(buffer: AVAudioPCMBuffer, isSpeech: Bool) {
        let closed: Bool = lock.withLock {
            let format = buffer.format
            let bufferDuration = Double(buffer.frameLength) / format.sampleRate

            if isSpeech {
                silenceDuration = 0
                if currentChunk == nil {
                    startChunkLocked()
                    for earlier in preRoll {
                        appendAudioLocked(earlier, sourceFormat: earlier.format)
                        measureLocked(earlier)
                    }
                    chunkDuration += preRollLength
                    preRoll.removeAll()
                    preRollLength = 0
                }
                appendAudioLocked(buffer, sourceFormat: format)
                measureLocked(buffer)
                voicedDuration += bufferDuration
                chunkDuration += bufferDuration
                return chunkDuration >= config.maxChunkDuration && closeChunkLocked()
            }

            guard currentChunk != nil else {
                rememberPreRollLocked(buffer, duration: bufferDuration)
                return false
            }
            silenceDuration += bufferDuration
            if silenceDuration >= config.silenceToCloseChunk {
                return closeChunkLocked()
            }
            appendAudioLocked(buffer, sourceFormat: format)
            measureLocked(buffer)
            chunkDuration += bufferDuration
            return false
        }
        if closed {
            onChunkClosed?()
        }
    }

    func closeCurrentChunk() {
        if lock.withLock({ closeChunkLocked() }) {
            onChunkClosed?()
        }
    }

    private func startChunkLocked() {
        let id = UUID()
        let url = Self.directory.appendingPathComponent("\(id.uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: targetFormat.sampleRate,
            AVNumberOfChannelsKey: targetFormat.channelCount,
            AVEncoderBitRateKey: 32_000
        ]
        guard let file = try? AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        ) else {
            currentFile = nil
            currentChunk = nil
            return
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        let chunk = AudioChunk(id: id, startedAt: .now, endedAt: .now, filePath: url.path, status: .recording)
        currentFile = file
        currentChunk = chunk
        chunkDuration = 0
        silenceDuration = 0
        voicedDuration = 0
        sumOfSquares = 0
        sampleCount = 0
        try? database.insertChunk(chunk)
    }

    private func appendAudioLocked(_ buffer: AVAudioPCMBuffer, sourceFormat: AVAudioFormat) {
        guard let file = currentFile else { return }
        do {
            if formatsMatch(sourceFormat, targetFormat) {
                try file.write(from: buffer)
                return
            }
            if lastSourceFormat != sourceFormat {
                converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
                lastSourceFormat = sourceFormat
            }
            guard let converter else { return }
            let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
            let outFrameCapacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrameCapacity) else { return }

            var suppliedInput = false
            var conversionError: NSError?
            converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
                if suppliedInput {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                suppliedInput = true
                inputStatus.pointee = .haveData
                return buffer
            }
            if let conversionError {
                throw conversionError
            }
            if outBuffer.frameLength > 0 {
                try file.write(from: outBuffer)
            }
        } catch {
            // Drop this buffer; the chunk continues with whatever was written so far.
        }
    }

    /// Releasing the AVAudioFile finalizes the AAC container before the row
    /// is marked pending.
    /// Returns true only when the chunk should be transcribed.
    private func closeChunkLocked() -> Bool {
        guard let chunk = currentChunk else { return false }
        let measurement = ChunkGate.Measurement(
            voicedSeconds: voicedDuration,
            totalSeconds: chunkDuration,
            rms: sampleCount > 0 ? Float((sumOfSquares / Double(sampleCount)).squareRoot()) : 0
        )
        currentFile = nil
        currentChunk = nil
        converter = nil
        lastSourceFormat = nil
        chunkDuration = 0
        silenceDuration = 0
        voicedDuration = 0
        sumOfSquares = 0
        sampleCount = 0

        // Whisper hallucinates on silence and noise: don't feed it any.
        if let reason = ChunkGate.rejection(for: measurement, config: config) {
            logger.info("Chunk \(chunk.id.uuidString, privacy: .public) gated: \(reason, privacy: .public)")
            try? database.closeChunk(id: chunk.id, endedAt: .now, measurement: measurement, gateReason: reason)
            try? FileManager.default.removeItem(atPath: chunk.filePath)
            return false
        }
        try? database.closeChunk(id: chunk.id, endedAt: .now, measurement: measurement)
        return true
    }

    /// Adds a buffer to the open chunk's RMS.
    private func measureLocked(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        var sum: Double = 0
        for channel in 0..<channels {
            let samples = data[channel]
            for index in 0..<frames {
                sum += Double(samples[index] * samples[index])
            }
        }
        sumOfSquares += sum
        sampleCount += frames * channels
    }

    /// The tap reuses its buffers, so pre-roll keeps copies.
    private func rememberPreRollLocked(_ buffer: AVAudioPCMBuffer, duration: TimeInterval) {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, destination) {
            guard let fromData = from.mData, let toData = to.mData else { continue }
            memcpy(toData, fromData, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        preRoll.append(copy)
        preRollLength += duration
        while preRollLength > config.preRollDuration, preRoll.count > 1 {
            let dropped = preRoll.removeFirst()
            preRollLength -= Double(dropped.frameLength) / dropped.format.sampleRate
        }
    }

    private func formatsMatch(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
        a.sampleRate == b.sampleRate && a.channelCount == b.channelCount && a.commonFormat == b.commonFormat
    }
}
