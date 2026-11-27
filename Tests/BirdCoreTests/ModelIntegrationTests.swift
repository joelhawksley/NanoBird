import CoreML
import Foundation
import XCTest
@testable import BirdCore

final class ModelIntegrationTests: XCTestCase {
    func testRealEngineWithCompiledModelsAndTwoWindows() async throws {
        guard ProcessInfo.processInfo.environment["BIRDNET_INTEGRATION"] == "1" else {
            throw XCTSkip("Set BIRDNET_INTEGRATION=1 after model conversion to exercise the real Core ML engine.")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let models = root.appendingPathComponent("Resources/Models")
        let fixtures = root.appendingPathComponent("conversion-output")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["Acoustic", "Metadata"] {
            let compiled = try await MLModel.compileModel(at: models.appendingPathComponent("\(name).mlpackage"))
            defer { try? FileManager.default.removeItem(at: compiled) }
            try FileManager.default.copyItem(at: compiled, to: directory.appendingPathComponent("\(name).mlmodelc"))
        }
        for file in ["manifest.json", "labels.txt", "frontend.json", "mel0.bin", "mel1.bin", "hann0.bin", "hann1.bin"] {
            try FileManager.default.copyItem(at: models.appendingPathComponent(file), to: directory.appendingPathComponent(file))
        }
        let engine = BirdNETEngine(directory: directory)
        let now = Date()
        let fix = LocationFix(latitude: 42, longitude: -76, accuracy: 10, timestamp: now)
        let recordingDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-01-01T12:00:00Z"))
        let key = FilterKey(fix: fix, date: recordingDate, timeZone: TimeZone(secondsFromGMT: 0)!)
        let eligible = try await engine.eligible(for: key)
        let names = ["reference_0", "reference_1"]
        let waves = try names.map { try SpectralFrontend.floats(fixtures.appendingPathComponent("\($0).pcm")) }
        let expectedScores = try names.map { try SpectralFrontend.floats(fixtures.appendingPathComponent("\($0).scores")) }
        let labels = try String(contentsOf: models.appendingPathComponent("labels.txt"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
        let expected = try BirdPolicy.rank(windows: expectedScores, eligible: eligible, labels: labels)
        let actual = try await engine.identify(samples: waves.flatMap { $0 }, key: key, eligible: eligible)
        XCTAssertEqual(actual.first?.commonName, "Black-capped Chickadee")
        XCTAssertEqual(actual.map(\.index), expected.map(\.index))
        for (lhs, rhs) in zip(actual, expected) {
            XCTAssertEqual(lhs.score, rhs.score, accuracy: 0.0005)
        }
        let expectedSingle = try BirdPolicy.rank(windows: [expectedScores[0]], eligible: eligible, labels: labels)
        let single = try await engine.identify(samples: waves[0], key: key, eligible: eligible)
        XCTAssertEqual(single.map(\.index), expectedSingle.map(\.index))
        for (lhs, rhs) in zip(single, expectedSingle) {
            XCTAssertEqual(lhs.score, rhs.score, accuracy: 0.0005)
        }
        let cached = try await engine.eligible(for: key)
        XCTAssertEqual(cached, eligible)
        do {
            _ = try await engine.identify(samples: waves.flatMap { $0 }, key: key, eligible: [])
            XCTFail("An empty filter must not run unfiltered inference")
        } catch BirdError.invalidModel {
            // Expected: engine requires the exact validated, cached filter.
        }
    }

    func testEngineRejectsMissingAssets() async {
        let engine = BirdNETEngine(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let fix = LocationFix(latitude: 0, longitude: 0, accuracy: 1, timestamp: Date())
        do {
            _ = try await engine.eligible(for: FilterKey(fix: fix, date: Date()))
            XCTFail("Missing models must fail, not produce placeholder predictions")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }
}
