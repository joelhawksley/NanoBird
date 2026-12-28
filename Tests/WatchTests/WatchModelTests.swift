import CoreML
import AVFoundation
import AppIntents
import XCTest
@testable import BirdNETWatch

final class WatchModelTests: XCTestCase {
    @MainActor
    func testBackgroundPolicyAndAudioMode() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String], ["audio", "location"])
        for phase in AppModel.Phase.allCases {
            XCTAssertEqual(phase.isStarting, [.permission, .locating, .filtering].contains(phase))
        }
    }

    @MainActor
    func testScreenshotModeStartsWithUnsavedResultsAndCanListenAgain() {
        let model = AppModel(isScreenshotMode: true)
        XCTAssertEqual(model.phase, .recording)
        XCTAssertTrue(model.isListening)
        XCTAssertEqual(model.selectedTab, 0)
        XCTAssertEqual(model.result?.detections.map(\.commonName), ["American Robin", "House Finch"])
        XCTAssertTrue(model.history.isEmpty)

        model.cancel()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertFalse(model.isListening)
        model.listen()
        XCTAssertEqual(model.phase, .recording)
        XCTAssertTrue(model.isListening)
        XCTAssertTrue(model.history.isEmpty)
    }

    @MainActor
    func testOnlyHealthyRecordingCategoryChangesAreIgnored() {
        XCTAssertTrue(AudioCapture.isExpectedCategoryChange(.categoryChange, category: .record, engineIsRunning: true))
        XCTAssertFalse(AudioCapture.isExpectedCategoryChange(.categoryChange, category: .playback, engineIsRunning: true))
        XCTAssertFalse(AudioCapture.isExpectedCategoryChange(.categoryChange, category: .record, engineIsRunning: false))
        XCTAssertFalse(AudioCapture.isExpectedCategoryChange(.oldDeviceUnavailable, category: .record, engineIsRunning: true))
        XCTAssertFalse(AudioCapture.isExpectedCategoryChange(.noSuitableRouteForCategory, category: .record, engineIsRunning: true))
        XCTAssertFalse(AudioCapture.isExpectedCategoryChange(nil, category: .record, engineIsRunning: true))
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

    func testStreamingBackpressureRetainsOnlyNewestCompleteWindow() async throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let date = Date()
        let pair = AsyncThrowingStream<AudioWindow, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let processor = try StreamingAudioProcessor(format: format,
            fix: LocationFix(latitude: 42, longitude: -76, accuracy: 10, timestamp: date),
            continuation: pair.continuation) { error in XCTFail("Unexpected conversion failure: \(error)") }
        let size = AudioWindowBuffer.sampleCount
        let source = (0..<(size * 3 + 17)).map { Float($0 / size) * 0.25 }
        for offset in stride(from: 0, to: source.count, by: 4096) {
            let samples = Array(source[offset..<min(source.count, offset + 4096)])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            try XCTUnwrap(buffer.floatChannelData?[0]).update(from: samples, count: samples.count)
            processor.receive(buffer, at: date)
        }
        processor.stop()
        var iterator = pair.stream.makeAsyncIterator()
        let next = try await iterator.next()
        let window = try XCTUnwrap(next)
        XCTAssertEqual(window.samples, Array(repeating: 0.5, count: size))
        XCTAssertEqual(window.date, date)
        let end = try await iterator.next()
        XCTAssertNil(end, "Only one pending window is allowed; partial tails are discarded")
    }

    func testStreamingResamplesStereo44100ToMono48000() async throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false))
        let date = Date()
        let pair = AsyncThrowingStream<AudioWindow, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let processor = try StreamingAudioProcessor(format: format,
            fix: LocationFix(latitude: 42, longitude: -76, accuracy: 10, timestamp: date),
            continuation: pair.continuation) { error in XCTFail("Unexpected resampling failure: \(error)") }
        for offset in stride(from: 0, to: 176_400, by: 4096) {
            let count = min(4096, 176_400 - offset)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            for index in 0..<count {
                let value = Float(0.5 * sin(2 * Double.pi * 440 * Double(offset + index) / 44_100))
                channels[0][index] = value
                channels[1][index] = value
            }
            processor.receive(buffer, at: date)
        }
        processor.stop()
        var iterator = pair.stream.makeAsyncIterator()
        let next = try await iterator.next()
        let window = try XCTUnwrap(next)
        XCTAssertEqual(window.samples.count, 144_000)
        let rms = sqrt(window.samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(window.samples.count))
        XCTAssertEqual(rms, 0.5 / sqrt(2), accuracy: 0.02)
        let end = try await iterator.next()
        XCTAssertNil(end)
    }

    func testStreamingStopsOnExpiredLocationWithoutRestart() async throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let date = Date()
        let pair = AsyncThrowingStream<AudioWindow, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let failure = expectation(description: "Expired location stops capture")
        failure.assertForOverFulfill = true
        let processor = try StreamingAudioProcessor(format: format,
            fix: LocationFix(latitude: 42, longitude: -76, accuracy: 10, timestamp: date),
            continuation: pair.continuation) { _ in failure.fulfill() }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        buffer.frameLength = 4096
        processor.receive(buffer, at: date.addingTimeInterval(121))
        processor.updateLocation(LocationFix(latitude: 42, longitude: -76, accuracy: 10, timestamp: date.addingTimeInterval(121)))
        processor.receive(buffer, at: date.addingTimeInterval(121))
        var iterator = pair.stream.makeAsyncIterator()
        do {
            _ = try await iterator.next()
            XCTFail("No unfiltered window may be delivered after location expiry")
        } catch BirdError.locationUnavailable {
        }
        await fulfillment(of: [failure], timeout: 1)
        processor.stop()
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
        let single = try await engine.identify(samples: waveform, key: key, eligible: eligible)
        XCTAssertEqual(single.map(\.index), expected.map(\.index))
        for (lhs, rhs) in zip(single, expected) {
            XCTAssertEqual(lhs.score, rhs.score, accuracy: 0.0005)
        }
        let movedKey = FilterKey(fix: LocationFix(latitude: 61, longitude: 20, accuracy: 10, timestamp: now),
                                 date: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        _ = try await engine.eligible(for: movedKey)
        do {
            _ = try await engine.identify(samples: waveform, key: key, eligible: eligible)
            XCTFail("Moving to a different filter must invalidate the old inference key")
        } catch BirdError.invalidModel {
        }
        _ = try await engine.eligible(for: key)
        do {
            _ = try await engine.identify(samples: Array(waveform.dropLast()), key: key, eligible: eligible)
            XCTFail("A partial streaming window must not be padded or inferred")
        } catch BirdError.invalidModel {
        }
        XCTAssertFalse(LocationFix(latitude: 42, longitude: -76, accuracy: -1, timestamp: now).isUsable(at: now))
        XCTAssertFalse(LocationFix(latitude: 42, longitude: -76, accuracy: 1, timestamp: now.addingTimeInterval(-121)).isUsable(at: now))
    }
}
