import Foundation
import OSLog
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Phase: CaseIterable {
        case ready, permission, locating, filtering, recording, stopping

        var isStarting: Bool {
            switch self {
            case .permission, .locating, .filtering: return true
            case .ready, .recording, .stopping: return false
            }
        }
    }

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var result: Identification?
    @Published private(set) var history: [Identification] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var persistenceError: String?
    @Published private(set) var isListening = false
    @Published var selectedTab = 0
    let isScreenshotMode: Bool
    private let location = LocationService()
    private let audio = AudioCapture()
    private let modelDirectory: URL
    private let engine: BirdNETEngine
    private let historyStore: HistoryStore
    private let logger = Logger(subsystem: "org.birdnet.watch", category: "session")
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var canSaveHistory = true
    private var siriRequest = ForegroundIdentificationRequest()
    private var isSceneActive = false
    private var isViewReady = false
    private var foregroundWait: CheckedContinuation<Void, Error>?
    private var locationMonitor: Task<Void, Never>?

    var isBusy: Bool { phase != .ready }

    func requestFromSiri() {
        siriRequest.request(isBusy: task != nil)
        // Let foreground/scene delivery catch up with a warm Siri invocation.
        Task { @MainActor in
            await Task.yield()
            consumeSiriRequest()
        }
    }

    func setViewReady(_ ready: Bool) {
        isViewReady = ready
        consumeSiriRequest()
    }

    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        if active {
            let continuation = foregroundWait
            foregroundWait = nil
            continuation?.resume()
        }
        consumeSiriRequest()
    }

    func sceneDidEnterBackground() {
        if phase.isStarting { cancel() }
    }

    func waitForForeground() async throws {
        try Task.checkCancellation()
        guard !isSceneActive else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                foregroundWait = continuation
            }
        } onCancel: {
            Task { @MainActor in
                let continuation = self.foregroundWait
                self.foregroundWait = nil
                continuation?.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
    }

    private func consumeSiriRequest() {
        if siriRequest.consume(isActive: isSceneActive, isViewReady: isViewReady, isBusy: task != nil) {
            listen()
        }
    }

    init(isScreenshotMode: Bool = ProcessInfo.processInfo.arguments.contains("-NanoScreenshotMode")) {
        self.isScreenshotMode = isScreenshotMode
        modelDirectory = Bundle.main.resourceURL!.appendingPathComponent("Models")
        engine = BirdNETEngine(directory: modelDirectory)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        historyStore = HistoryStore(url: support.appendingPathComponent("history.json"))
        if isScreenshotMode {
            listen()
            return
        }
        do {
            try audio.removeLegacyAudio()
        } catch {
            errorMessage = "A temporary recording could not be deleted: \(error.localizedDescription). Retry before identifying."
            logger.error("Audio cleanup failed: \(error.localizedDescription, privacy: .public)")
        }
        do {
            history = try historyStore.load()
        } catch {
            canSaveHistory = false
            persistenceError = "History could not be opened: \(error.localizedDescription). The existing file has not been overwritten."
            logger.error("History load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func listen() {
        guard task == nil else { return }
        siriRequest.cancel()
        selectedTab = 0
        errorMessage = nil
        result = nil
        if isScreenshotMode {
            do {
                let labels = try String(contentsOf: modelDirectory.appendingPathComponent("labels.txt"), encoding: .utf8)
                    .split(whereSeparator: \.isNewline).map(String.init)
                var scores = Array(repeating: Float(0), count: labels.count)
                var eligible = Set<Int>()
                for (species, score) in [("Turdus migratorius", Float(0.98)), ("Haemorhous mexicanus", Float(0.91))] {
                    guard let index = labels.firstIndex(where: { $0.hasPrefix("\(species)_") }) else {
                        throw BirdError.invalidModel("missing screenshot species: \(species)")
                    }
                    scores[index] = score
                    eligible.insert(index)
                }
                let detections = try BirdPolicy.rank(windows: [scores], eligible: eligible, labels: labels)
                let date = Date()
                result = Identification(date: date, week: BirdPolicy.seasonalWeek(for: date), detections: detections)
                phase = .recording
                isListening = true
            } catch {
                errorMessage = error.localizedDescription
                logger.error("Screenshot results could not be loaded: \(error.localizedDescription, privacy: .public)")
            }
            return
        }
        phase = .permission
        let token = UUID()
        generation = token
        task = Task {
            defer {
                stopServices()
                if generation == token {
                    task = nil
                    phase = .ready
                }
            }
            do {
                try Task.checkCancellation()
                try audio.removeLegacyAudio()
                phase = .permission
                try await audio.requestPermission()
                try Task.checkCancellation()
                phase = .locating
                location.onFix = { [weak self] fix in self?.audio.updateLocation(fix) }
                location.onFailure = { [weak self] error in self?.failSession(error) }
                let fix = try await location.locate()
                try Task.checkCancellation()
                let date = Date()
                let key = FilterKey(fix: fix, date: date)
                phase = .filtering
                _ = try await engine.eligible(for: key)
                let currentFix = try usableLocation()
                try Task.checkCancellation()
                guard isSceneActive else {
                    throw BirdError.capture("Open the app to start listening, then retry.")
                }
                let windows = try audio.start(fix: currentFix) { [weak self] error in self?.failSession(error) }
                phase = .recording
                isListening = true
                locationMonitor = Task { [weak self] in
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(1))
                            guard let self else { return }
                            _ = try usableLocation()
                            try audio.checkRunning()
                        }
                    } catch is CancellationError {
                    } catch {
                        self?.failSession(error)
                    }
                }
                for try await window in windows {
                    try Task.checkCancellation()
                    if !isSceneActive {
                        try await waitForForeground()
                        // Discard the held old window; the stream has retained only its newest replacement.
                        continue
                    }
                    let fix = try usableLocation()
                    let key = FilterKey(fix: fix, date: window.date)
                    guard key.week == BirdPolicy.seasonalWeek(for: Date()) else { continue }
                    let eligible = try await engine.eligible(for: key)
                    try Task.checkCancellation()
                    guard isSceneActive else { continue }
                    guard key == FilterKey(fix: try usableLocation(), date: Date()) else { continue }
                    let detections = try await engine.identify(samples: window.samples, key: key, eligible: eligible)
                    try Task.checkCancellation()
                    guard isSceneActive, generation == token else { continue }
                    guard key == FilterKey(fix: try usableLocation(), date: Date()) else { continue }
                    publish(Identification(id: token, date: window.date, week: key.week, detections: detections))
                }
            } catch is CancellationError {
                // Cancellation is an explicit user/lifecycle action, not an identification failure.
            } catch {
                if generation == token {
                    errorMessage = error.localizedDescription
                    logger.error("Identification failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func usableLocation() throws -> LocationFix {
        try location.checkAccess()
        guard let fix = location.latestFix, fix.isUsable(at: Date()) else {
            throw BirdError.locationUnavailable
        }
        return fix
    }

    private func publish(_ window: Identification) {
        let identification = result?.mergingWindow(window) ?? window
        if let result, result.id == identification.id,
           result.detections == identification.detections, persistenceError == nil { return }
        result = identification
        guard canSaveHistory else { return }
        var updated = history.filter { $0.id != identification.id }
        updated.insert(identification, at: 0)
        updated = Array(updated.prefix(100))
        do {
            try historyStore.save(updated)
            history = updated
            persistenceError = nil
        } catch {
            persistenceError = "This result was not saved: \(error.localizedDescription)."
            logger.error("History save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func failSession(_ error: Error) {
        guard task != nil else { return }
        errorMessage = error.localizedDescription
        logger.error("Listening stopped: \(error.localizedDescription, privacy: .public)")
        cancel()
    }

    private func stopServices() {
        isListening = false
        locationMonitor?.cancel()
        locationMonitor = nil
        location.cancel()
        do { try audio.stop() } catch {
            errorMessage = "Listening could not cleanly release the audio session: \(error.localizedDescription). Retry."
            logger.error("Audio shutdown failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func cancel() {
        siriRequest.cancel()
        if isScreenshotMode {
            isListening = false
            phase = .ready
            return
        }
        task?.cancel()
        if task != nil { phase = .stopping }
        stopServices()
        // Keep the task busy until the non-preemptible Core ML call has returned.
    }

    func clearHistory() {
        do {
            try historyStore.save([])
            history = []
            canSaveHistory = true
            persistenceError = nil
        } catch {
            persistenceError = "History could not be deleted: \(error.localizedDescription)."
            logger.error("History deletion failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
