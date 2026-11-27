import CoreML
import AVFoundation
import AppIntents
import XCTest
@testable import BirdNETWatch

final class WatchModelTests: XCTestCase {
    @MainActor
    func testBackgroundPolicyAndAudioMode() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String], ["audio"])
        XCTAssertEqual(AppModel.Phase.recording.rawValue, "Listening")
        for phase in AppModel.Phase.allCases {
            XCTAssertEqual(phase.cancelsOnBackground, [.permission, .locating, .filtering].contains(phase))
        }
    }

    @MainActor
    func testForegroundWaitResumesOnlyOnActivation() async throws {
        let model = AppModel()
        model.setSceneActive(false)
        var resumed = false
        let task = Task { @MainActor in
            try await model.waitForForeground()
            resumed = true
        }
        await Task.yield()
        model.sceneDidEnterBackground()
        await Task.yield()
        XCTAssertFalse(resumed)
        model.setSceneActive(true)
        try await task.value
        XCTAssertTrue(resumed)
        try await model.waitForForeground()
    }

    @MainActor
    func testForegroundWaitCancellationDoesNotResumeWork() async throws {
        let model = AppModel()
        model.setSceneActive(false)
        let task = Task { @MainActor in try await model.waitForForeground() }
        await Task.yield()
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelled foreground wait must throw")
        } catch is CancellationError {
        }
        model.setSceneActive(true)
        try await model.waitForForeground()
    }

    @MainActor
    func testSiriIntentWaitsForForegroundAndViewReadiness() async throws {
        let model = AppModel.shared
        model.setSceneActive(false)
        model.setViewReady(false)
        defer { model.cancel() }
        XCTAssertTrue(IdentifyBirdIntent.openAppWhenRun)
        if #available(watchOS 26.0, *) {
            XCTAssertEqual(IdentifyBirdIntent.supportedModes, .foreground)
        }
        _ = try await IdentifyBirdIntent().perform()
        _ = try await IdentifyBirdIntent().perform()
        await Task.yield()
        XCTAssertEqual(model.phase, .ready)
        model.setSceneActive(true)
        XCTAssertEqual(model.phase, .ready, "Siri must not request microphone access until the view is ready")
        model.cancel()
        XCTAssertEqual(model.phase, .ready)
    }

    @MainActor
    func testCapturePCM16DecodingAndShortRecordingRejection() throws {
        let fixtures = Bundle(for: Self.self)
        let inputURL = try XCTUnwrap(fixtures.url(forResource: "noise", withExtension: "pcm"))
        let waveform = try SpectralFrontend.floats(inputURL)
        let source = waveform + waveform + Array(waveform.prefix(9600))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(source.count)))
        buffer.frameLength = AVAudioFrameCount(source.count)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        channel.update(from: source, count: source.count)
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false
            ])
            try file.write(from: buffer)
        }
        let decoded = try AudioCapture.readSamples(from: url)
        XCTAssertEqual(decoded.count, 288_000)
        for index in stride(from: 0, to: decoded.count, by: 1000) {
            XCTAssertEqual(decoded[index], source[index], accuracy: 1 / 32768)
        }
        buffer.frameLength = 48_000
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        XCTAssertThrowsError(try AudioCapture.readSamples(from: url))
    }

    func testCPUInferenceOnWatchRuntime() async throws {
        let resources = try XCTUnwrap(Bundle.main.resourceURL)
        let fixtures = Bundle(for: Self.self)
        let inputURL = try XCTUnwrap(fixtures.url(forResource: "noise", withExtension: "pcm"))
        let scoresURL = try XCTUnwrap(fixtures.url(forResource: "noise", withExtension: "scores"))
        let waveform = try SpectralFrontend.floats(inputURL)
        let scores = try SpectralFrontend.floats(scoresURL)
        let labels = try String(contentsOf: resources.appendingPathComponent("Models/labels.txt"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
        let engine = BirdNETEngine(directory: resources.appendingPathComponent("Models"))
        let now = Date()
        let fix = LocationFix(latitude: 60, longitude: 20, accuracy: 10, timestamp: now)
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-01-01T12:00:00Z"))
        let key = FilterKey(fix: fix, date: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        let eligible = try await engine.eligible(for: key)
        let expected = try BirdPolicy.rank(windows: [scores, scores], eligible: eligible, labels: labels)
        let results = try await engine.identify(samples: waveform + waveform, key: key, eligible: eligible)
        XCTAssertEqual(results.first?.commonName, "Lesser Spotted Woodpecker")
        XCTAssertEqual(results.map(\.index), expected.map(\.index))
        for (lhs, rhs) in zip(results, expected) {
            XCTAssertEqual(lhs.score, rhs.score, accuracy: 0.0005)
        }
        XCTAssertFalse(LocationFix(latitude: 42, longitude: -76, accuracy: -1, timestamp: now).isUsable(at: now))
        XCTAssertFalse(LocationFix(latitude: 42, longitude: -76, accuracy: 1, timestamp: now.addingTimeInterval(-121)).isUsable(at: now))
    }
}
