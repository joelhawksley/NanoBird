import Foundation
import OSLog
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Phase: String {
        case ready = "Ready"
        case permission = "Checking permissions"
        case locating = "Finding your location"
        case filtering = "Checking local species"
        case recording = "Listening for 6 seconds"
        case analyzing = "Identifying birds"
    }

    @Published private(set) var phase: Phase = .ready
    @Published private(set) var result: Identification?
    @Published private(set) var history: [Identification] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var persistenceError: String?
    @Published var selectedTab = 0
    private let location = LocationService()
    private let audio = AudioCapture()
    private let engine: BirdNETEngine
    private let historyStore: HistoryStore
    private let logger = Logger(subsystem: "org.birdnet.watch", category: "session")
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var canSaveHistory = true
    private var siriRequest = ForegroundIdentificationRequest()
    private var isSceneActive = false
    private var isViewReady = false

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
        consumeSiriRequest()
    }

    private func consumeSiriRequest() {
        if siriRequest.consume(isActive: isSceneActive, isViewReady: isViewReady, isBusy: task != nil) {
            listen()
        }
    }

    init() {
        engine = BirdNETEngine(directory: Bundle.main.resourceURL!.appendingPathComponent("Models"))
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        historyStore = HistoryStore(url: support.appendingPathComponent("history.json"))
        do {
            try audio.removeAudio()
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
        phase = .permission
        errorMessage = nil
        result = nil
        let token = UUID()
        generation = token
        task = Task {
            defer {
                if generation == token {
                    task = nil
                    phase = .ready
                }
            }
            do {
                phase = .permission
                try await audio.requestPermission()
                try Task.checkCancellation()
                phase = .locating
                let fix = try await location.locate()
                try Task.checkCancellation()
                let date = Date()
                let key = FilterKey(fix: fix, date: date)
                phase = .filtering
                let eligible = try await engine.eligible(for: key)
                try requireLocation(fix, key: key)
                try Task.checkCancellation()
                phase = .recording
                let samples = try await audio.record()
                try requireLocation(fix, key: key)
                try Task.checkCancellation()
                phase = .analyzing
                let detections = try await engine.identify(samples: samples, key: key, eligible: eligible)
                try Task.checkCancellation()
                try location.checkAccess()
                guard generation == token else { return }
                let identification = Identification(date: date, week: key.week, detections: detections)
                result = identification
                if canSaveHistory {
                    var updated = history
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

    private func requireLocation(_ fix: LocationFix, key: FilterKey) throws {
        try location.checkAccess()
        guard fix.isUsable(at: Date()), key == FilterKey(fix: fix, date: Date()) else {
            throw BirdError.locationUnavailable
        }
    }

    func cancel() {
        siriRequest.cancel()
        task?.cancel()
        location.cancel()
        audio.cancel()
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
