import CoreML
import CryptoKit
import Foundation
import OSLog

public actor BirdNETEngine {
    private struct Manifest: Decodable {
        let version: String
        let labelCount: Int
        let acousticInput: String
        let metadataInput: String
        let output: String
        let locationThreshold: Float
        let files: [String: String]
    }

    private let directory: URL
    private let logger = Logger(subsystem: "org.birdnet.watch", category: "inference")
    private var manifest: Manifest?
    private var labels: [String] = []
    private var cachedFilter: (FilterKey, Set<Int>)?

    public init(directory: URL) {
        self.directory = directory
    }

    private func validateAssets() throws -> Manifest {
        if let manifest { return manifest }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        guard manifest.version == BirdPolicy.modelVersion, manifest.labelCount == BirdPolicy.labelCount,
              manifest.locationThreshold == BirdPolicy.locationThreshold else {
            throw BirdError.invalidModel("manifest version")
        }
        let required = ["labels.txt", "frontend.json", "mel0.bin", "mel1.bin", "hann0.bin", "hann1.bin"]
        for file in required {
            let data = try Data(contentsOf: directory.appendingPathComponent(file))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == manifest.files[file] else { throw BirdError.invalidModel("\(file) checksum") }
        }
        let text = try String(contentsOf: directory.appendingPathComponent("labels.txt"), encoding: .utf8)
        let entries = text.split(whereSeparator: \.isNewline).map(String.init)
        guard entries.count == BirdPolicy.labelCount, Set(entries).count == entries.count else {
            throw BirdError.invalidModel("labels")
        }
        labels = entries
        self.manifest = manifest
        return manifest
    }

    private func load(_ name: String) throws -> MLModel {
        let url = directory.appendingPathComponent("\(name).mlmodelc")
        let configuration = MLModelConfiguration()
        // FP32 CPU path is the validated baseline. Do not assume a Watch ANE.
        configuration.computeUnits = .cpuOnly
        return try MLModel(contentsOf: url, configuration: configuration)
    }

    private func predict(_ model: MLModel, input: String, values: [Float], shape: [NSNumber], output: String) throws -> [Float] {
        let array = try MLMultiArray(shape: shape, dataType: .float32)
        guard array.count == values.count else { throw BirdError.invalidModel("input shape") }
        for (index, value) in values.enumerated() { array[index] = NSNumber(value: value) }
        let features = try MLDictionaryFeatureProvider(dictionary: [input: MLFeatureValue(multiArray: array)])
        let result = try model.prediction(from: features)
        guard let scores = result.featureValue(for: output)?.multiArrayValue, scores.count == BirdPolicy.labelCount else {
            throw BirdError.invalidModel("output shape")
        }
        return (0..<scores.count).map { scores[$0].floatValue }
    }

    public func eligible(for key: FilterKey) throws -> Set<Int> {
        let manifest = try validateAssets()
        if let cachedFilter, cachedFilter.0 == key { return cachedFilter.1 }
        try Task.checkCancellation()
        let started = Date()
        let eligible: Set<Int> = try autoreleasepool {
            let model = try load("Metadata")
            let encoding = SpectralFrontend.metadata(latitude: key.latitude, longitude: key.longitude, week: Float(key.week))
            return try BirdPolicy.eligibleSpecies(predict(model, input: manifest.metadataInput, values: encoding,
                                                         shape: [1, 144], output: manifest.output))
        }
        try Task.checkCancellation()
        cachedFilter = (key, eligible)
        logger.info("Metadata load/prediction: \(Date().timeIntervalSince(started), privacy: .public)s")
        return eligible
    }

    public func identify(samples: [Float], key: FilterKey, eligible: Set<Int>) throws -> [Detection] {
        let manifest = try validateAssets()
        guard [144_000, 288_000].contains(samples.count), cachedFilter?.0 == key, cachedFilter?.1 == eligible else {
            throw BirdError.invalidModel("audio length or location filter mismatch")
        }
        try Task.checkCancellation()
        let started = Date()
        let result: [Detection] = try autoreleasepool {
            let frontend = try SpectralFrontend(directory: directory)
            let model = try load("Acoustic")
            var windows: [[Float]] = []
            for offset in stride(from: 0, to: samples.count, by: 144_000) {
                try Task.checkCancellation()
                let values = try frontend.spectrogram(Array(samples[offset..<(offset + 144_000)]))
                windows.append(try predict(model, input: manifest.acousticInput, values: values,
                                           shape: [1, 96, 511, 2], output: manifest.output))
            }
            return try BirdPolicy.rank(windows: windows, eligible: eligible, labels: labels)
        }
        try Task.checkCancellation()
        logger.info("Acoustic load/frontend/\(samples.count / 144_000, privacy: .public) windows: \(Date().timeIntervalSince(started), privacy: .public)s")
        return result
    }
}
