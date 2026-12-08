@preconcurrency import AVFoundation
import Foundation

@MainActor
final class AudioCapture {
    private var engine: AVAudioEngine?
    private var processor: StreamingAudioProcessor?
    private var observers: [NSObjectProtocol] = []
    private var sessionActive = false
    private var tapInstalled = false
    private var identity = UUID()

    func requestPermission() async throws {
        try Task.checkCancellation()
        let allowed = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard allowed else { throw BirdError.microphonePermission }
        try Task.checkCancellation()
    }

    func start(fix: LocationFix, onFailure: @escaping (Error) -> Void) throws -> AsyncThrowingStream<AudioWindow, Error> {
        try Task.checkCancellation()
        guard engine == nil, fix.isUsable(at: Date()) else { throw BirdError.locationUnavailable }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        sessionActive = true
        let token = UUID()
        identity = token
        do {
            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let pair = AsyncThrowingStream<AudioWindow, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let processor = try StreamingAudioProcessor(format: format, fix: fix, continuation: pair.continuation) { [weak self] error in
                Task { @MainActor in
                    guard let self, self.identity == token, self.engine != nil else { return }
                    onFailure(error)
                }
            }
            self.processor = processor
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
                processor.receive(buffer, at: Date())
            }
            tapInstalled = true
            for notification in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                                 AVAudioSession.mediaServicesWereResetNotification, .AVAudioEngineConfigurationChange] {
                observers.append(NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) { [weak self] event in
                    let routeReason = (event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)
                        .flatMap { AVAudioSession.RouteChangeReason(rawValue: $0.uintValue) }
                    Task { @MainActor in
                        guard let self, self.identity == token, let engine = self.engine else { return }
                        // Setting the recording category can deliver a delayed route-change notification.
                        if notification == AVAudioSession.routeChangeNotification,
                           Self.isExpectedCategoryChange(routeReason, category: session.category, engineIsRunning: engine.isRunning) {
                            return
                        }
                        onFailure(BirdError.capture("Listening was interrupted or the audio route changed. Open the app and retry."))
                    }
                })
            }
            engine.prepare()
            try engine.start()
            return pair.stream
        } catch {
            try stop()
            throw error
        }
    }

    static func isExpectedCategoryChange(_ reason: AVAudioSession.RouteChangeReason?,
                                         category: AVAudioSession.Category, engineIsRunning: Bool) -> Bool {
        reason == .categoryChange && category == .record && engineIsRunning
    }

    func updateLocation(_ fix: LocationFix) {
        processor?.updateLocation(fix)
    }

    func checkRunning() throws {
        guard let engine, engine.isRunning else {
            throw BirdError.capture("The microphone stopped listening. Open the app and retry.")
        }
    }

    func stop() throws {
        identity = UUID()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        processor?.stop()
        processor = nil
        if let engine {
            engine.stop()
            if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
            tapInstalled = false
            self.engine = nil
        }
        if sessionActive {
            sessionActive = false
            try AVAudioSession.sharedInstance().setActive(false)
        }
    }

    func removeLegacyAudio() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("birdnet-recording.caf")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// Audio taps use this lock-protected processor directly, never enqueueing a Task per buffer.
final class StreamingAudioProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer
    private let continuation: AsyncThrowingStream<AudioWindow, Error>.Continuation
    private let onFailure: @Sendable (Error) -> Void
    private var windows = AudioWindowBuffer()
    private var fix: LocationFix
    private var stopped = false
    private static let maximumInputFrames: AVAudioFrameCount = 8192

    init(format: AVAudioFormat, fix: LocationFix,
         continuation: AsyncThrowingStream<AudioWindow, Error>.Continuation,
         onFailure: @escaping @Sendable (Error) -> Void) throws {
        guard (8000...192000).contains(format.sampleRate), (1...2).contains(format.channelCount),
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: outputFormat),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat,
                  frameCapacity: AVAudioFrameCount(ceil(Double(Self.maximumInputFrames) * 48_000 / format.sampleRate)) + 64) else {
            throw BirdError.capture("The microphone format could not be converted. Open the app and retry.")
        }
        self.converter = converter
        self.output = output
        self.fix = fix
        self.continuation = continuation
        self.onFailure = onFailure
    }

    func updateLocation(_ fix: LocationFix) {
        lock.lock()
        defer { lock.unlock() }
        self.fix = fix
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        windows = AudioWindowBuffer()
        continuation.finish()
    }

    func receive(_ buffer: AVAudioPCMBuffer, at date: Date) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        do {
            guard fix.isUsable(at: date) else { throw BirdError.locationUnavailable }
            guard buffer.frameLength <= Self.maximumInputFrames else {
                throw BirdError.capture("The microphone supplied an oversized audio buffer. Open the app and retry.")
            }
            var supplied = false
            var error: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &error) { _, flag in
                if supplied { flag.pointee = .noDataNow; return nil }
                supplied = true
                flag.pointee = .haveData
                return buffer
            }
            if let error { throw error }
            guard status != .error, let channel = output.floatChannelData?[0] else {
                throw BirdError.capture("Microphone conversion failed. Open the app and retry.")
            }
            if let window = try windows.append(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)), at: date) {
                // Slow inference/backgrounding replaces the pending window, not an ever-growing backlog.
                continuation.yield(window)
            }
        } catch {
            stopped = true
            windows = AudioWindowBuffer()
            continuation.finish(throwing: error)
            onFailure(error)
        }
    }
}
