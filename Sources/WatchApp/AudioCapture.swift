@preconcurrency import AVFoundation
import Foundation
import OSLog

@MainActor
final class AudioCapture: NSObject, AVAudioRecorderDelegate {
    private var recorder: AVAudioRecorder?
    private var pending: CheckedContinuation<Void, Error>?
    private var observers: [NSObjectProtocol] = []
    private var timeout: Task<Void, Never>?
    private let logger = Logger(subsystem: "org.birdnet.watch", category: "capture")
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("birdnet-recording.caf")

    func requestPermission() async throws {
        let allowed = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard allowed else { throw BirdError.microphonePermission }
        try Task.checkCancellation()
    }

    func record() async throws {
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                do {
                    try removeAudio()
                    let recorder = try AVAudioRecorder(url: url, settings: [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVSampleRateKey: 48_000,
                        AVNumberOfChannelsKey: 1,
                        AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false
                    ])
                    self.recorder = recorder
                    recorder.delegate = self
                    for notification in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                                         AVAudioSession.mediaServicesWereResetNotification] {
                        observers.append(NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) { [weak self] _ in
                            Task { @MainActor in
                                self?.finish(.failure(BirdError.capture("Recording was interrupted or the audio route changed. Retry when the microphone is available.")))
                            }
                        })
                    }
                    guard recorder.prepareToRecord() else {
                        throw BirdError.capture("The microphone could not prepare recording. Close other audio apps and retry.")
                    }
                    // Allow the already-open recording file to be written after the Watch locks.
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: url.path)
                    guard recorder.record(forDuration: 6.2) else {
                        throw BirdError.capture("The microphone could not start recording. Close other audio apps and retry.")
                    }
                    timeout = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(10)) } catch { return }
                        self?.finish(.failure(BirdError.capture("Recording timed out. Please retry.")))
                    }
                } catch {
                    finish(.failure(error))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    func cancel() {
        finish(.failure(CancellationError()))
    }

    func removeAudio() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    func readRecordedSamples() throws -> [Float] {
        try Self.readSamples(from: url)
    }

    private func finish(_ result: Result<Void, Error>) {
        guard let continuation = pending else { return }
        pending = nil
        timeout?.cancel()
        timeout = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        var finalResult = result
        if case .failure = finalResult {
            do { try removeAudio() } catch { finalResult = .failure(error) }
        }
        do { try AVAudioSession.sharedInstance().setActive(false) } catch {
            logger.error("Could not deactivate audio session: \(error.localizedDescription, privacy: .public)")
            if case .success = finalResult { finalResult = .failure(error) }
        }
        continuation.resume(with: finalResult)
    }

    static func readSamples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: outputFormat),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 320_000) else {
            throw BirdError.capture("The recorded audio format could not be converted. Please retry.")
        }
        try file.read(into: input)
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, flag in
            if supplied { flag.pointee = .endOfStream; return nil }
            supplied = true
            flag.pointee = .haveData
            return input
        }
        if let conversionError { throw conversionError }
        guard status != .error, output.frameLength >= 288_000, let channel = output.floatChannelData?[0] else {
            throw BirdError.capture("The recording was too short. Retry with the microphone available.")
        }
        return Array(UnsafeBufferPointer(start: channel, count: 288_000))
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            guard let self, self.recorder.map(ObjectIdentifier.init) == identity, pending != nil else { return }
            guard flag else {
                finish(.failure(BirdError.capture("Recording did not complete. Please retry.")))
                return
            }
            finish(.success(()))
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            guard let self, self.recorder.map(ObjectIdentifier.init) == identity else { return }
            finish(.failure(error ?? BirdError.capture("Audio recording failed. Please retry.")))
        }
    }
}
