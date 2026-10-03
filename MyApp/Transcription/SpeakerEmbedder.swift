import CoreML
import Foundation

/// Fixed-length voice embeddings for arbitrary speech segments.
///
/// Uses the WeSpeaker ResNet34 embedder and PLDA projector that ship in
/// `SpeakerModels.bundle` (Core ML, Neural Engine). Each segment's 256-d
/// embedding is projected to 128-d PLDA space, the background mean is
/// subtracted, and the result L2-normalized. Measured on real voices, raw
/// cosine similarities are compressed into 0.9–0.98 for everyone; centered
/// PLDA separates them (same person 0.45–0.82 pairwise, others ≤ 0.28).
nonisolated final class SpeakerEmbedder: @unchecked Sendable {
    static let sampleRate = 16_000
    /// The models take a fixed 30 s window.
    static let windowSamples = 480_000
    private static let maskFrames = 1767
    private static let rawDimension = 256

    private let preprocessor: MLModel
    private let embedder: MLModel
    private let plda: MLModel
    private let backgroundMean: [Float]
    private let lock = NSLock()

    init(modelFolder: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        let embedderFolder = modelFolder.appendingPathComponent("speaker_embedder/pyannote-v3/W8A16")
        preprocessor = try MLModel(contentsOf: embedderFolder.appendingPathComponent("SpeakerEmbedderPreprocessor.mlmodelc"), configuration: configuration)
        embedder = try MLModel(contentsOf: embedderFolder.appendingPathComponent("SpeakerEmbedder.mlmodelc"), configuration: configuration)
        plda = try MLModel(contentsOf: modelFolder.appendingPathComponent("speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc"), configuration: configuration)
        let meanURL = modelFolder.appendingPathComponent("background_mean.json")
        backgroundMean = (try? JSONDecoder().decode([Float].self, from: Data(contentsOf: meanURL))) ?? []
    }

    /// Embeds `samples` (16 kHz mono). Segments longer than 30 s use their
    /// first 30 s. Returns nil for audio too short to carry a voice.
    func embed(_ samples: ArraySlice<Float>) throws -> [Float]? {
        guard samples.count >= Self.sampleRate / 4 else { return nil }
        let projected = try lock.withLock { try pldaEmbedding(samples) }
        return Self.normalized(backgroundMean.count == projected.count
            ? zip(projected, backgroundMean).map { $0 - $1 }
            : projected)
    }

    /// Uncentered PLDA embedding, used to compute the background mean.
    ///
    /// Inputs are written through raw pointers: setting ~600k elements one
    /// `NSNumber` at a time cost far more CPU (and heat) than the models.
    func pldaEmbedding(_ samples: ArraySlice<Float>) throws -> [Float] {
        let count = min(samples.count, Self.windowSamples)
        let waveform = try MLMultiArray(shape: [1, NSNumber(value: Self.windowSamples)], dataType: .float16)
        waveform.withUnsafeMutableBufferPointer(ofType: Float16.self) { buffer, strides in
            let stride = strides[1]
            let base = samples.startIndex
            for index in 0..<Self.windowSamples {
                buffer[index * stride] = index < count ? Float16(samples[base + index]) : 0
            }
        }
        let features = try preprocessor.prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveforms": waveform]))
        guard let fbank = features.featureValue(for: "preprocessor_output_1")?.multiArrayValue else {
            throw SpeakerEmbedderError.unexpectedOutput
        }

        // One mask (the first of 64 slots) covering the segment's frames.
        let masks = try MLMultiArray(shape: [1, 64, NSNumber(value: Self.maskFrames)], dataType: .float16)
        let activeFrames = min(Self.maskFrames, Int(Double(count) / Double(Self.windowSamples) * Double(Self.maskFrames)))
        masks.withUnsafeMutableBufferPointer(ofType: Float16.self) { buffer, strides in
            for slot in 0..<64 {
                for frame in 0..<Self.maskFrames {
                    buffer[slot * strides[1] + frame * strides[2]] = slot == 0 && frame < activeFrames ? 1 : 0
                }
            }
        }
        let embedded = try embedder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "preprocessor_output_1": fbank,
            "speaker_masks": masks
        ]))
        guard let raw = embedded.featureValue(for: "speaker_embeddings")?.multiArrayValue else {
            throw SpeakerEmbedderError.unexpectedOutput
        }

        let first = (0..<Self.rawDimension).map { raw[[0, 0, NSNumber(value: $0)]].floatValue }
        let pldaInput = try MLMultiArray(shape: [1, 64, NSNumber(value: Self.rawDimension)], dataType: .float16)
        pldaInput.withUnsafeMutableBufferPointer(ofType: Float16.self) { buffer, strides in
            for slot in 0..<64 {
                for dimension in 0..<Self.rawDimension {
                    buffer[slot * strides[1] + dimension * strides[2]] = slot == 0 ? Float16(first[dimension]) : 0
                }
            }
        }
        let projected = try plda.prediction(from: MLDictionaryFeatureProvider(dictionary: ["embeddings": pldaInput]))
        guard let output = projected.featureValue(for: "plda_embeddings")?.multiArrayValue else {
            throw SpeakerEmbedderError.unexpectedOutput
        }
        let dimension = output.shape[2].intValue
        return (0..<dimension).map { output[[0, 0, NSNumber(value: $0)]].floatValue }
    }

    static func normalized(_ vector: [Float]) -> [Float] {
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? vector.map { $0 / norm } : vector
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var dot: Float = 0, normA: Float = 0, normB: Float = 0
        for index in a.indices {
            dot += a[index] * b[index]
            normA += a[index] * a[index]
            normB += b[index] * b[index]
        }
        guard normA > 0, normB > 0 else { return -1 }
        return dot / (normA.squareRoot() * normB.squareRoot())
    }
}

nonisolated enum SpeakerEmbedderError: Error {
    case unexpectedOutput
}
