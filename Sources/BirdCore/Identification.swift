import Foundation

public enum BirdError: LocalizedError {
    case locationUnavailable
    case locationPermission
    case microphonePermission
    case capture(String)
    case invalidModel(String)
    case noEligibleSpecies

    public var errorDescription: String? {
        switch self {
        case .locationUnavailable:
            return "A recent location accurate to 1 km is required. Move outdoors with a clear view of the sky, then retry."
        case .locationPermission:
            return "Enable Location Services and allow this app location access in Settings > Privacy & Security > Location Services on your Watch, then retry."
        case .microphonePermission:
            return "Allow this app microphone access in Settings > Privacy & Security > Microphone on your Watch, then retry."
        case .capture(let message):
            return message
        case .invalidModel(let message):
            return "The bundled BirdNET model is unavailable or invalid: \(message). Rebuild using tools/convert_models.py."
        case .noEligibleSpecies:
            return "No species passed the location/season filter here. Retry with a fresh location. Identification cannot run without filtering."
        }
    }
}

public struct LocationFix: Codable, Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let accuracy: Double
    public let timestamp: Date

    public init(latitude: Double, longitude: Double, accuracy: Double, timestamp: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.timestamp = timestamp
    }

    public func isUsable(at now: Date) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return latitude.isFinite && longitude.isFinite && accuracy.isFinite
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && (0...1000).contains(accuracy) && (-5...120).contains(age)
    }
}

public enum BirdPolicy {
    public static let labelCount = 6522
    public static let locationThreshold: Float = 0.03
    public static let scoreThreshold: Float = 0.25
    public static let modelVersion = "birdnet-v2.4-fp32-realfft-1"

    /// Birdnetlib's leap-aware 48-bin date mapping, not ISO week-of-year.
    public static func seasonalWeek(for date: Date, timeZone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let ordinal = calendar.ordinality(of: .day, in: .year, for: date)!
        let days = calendar.range(of: .day, in: .year, for: date)!.count
        return min(48, max(1, Int(ceil(Double(ordinal) / Double(days) * 48))))
    }

    public static func eligibleSpecies(_ scores: [Float]) throws -> Set<Int> {
        guard scores.count == labelCount, scores.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw BirdError.invalidModel("metadata scores")
        }
        let indices = Set(scores.indices.filter { scores[$0] >= locationThreshold })
        guard !indices.isEmpty else { throw BirdError.noEligibleSpecies }
        return indices
    }

    public static func rank(windows: [[Float]], eligible: Set<Int>, labels: [String]) throws -> [Detection] {
        guard labels.count == labelCount, !windows.isEmpty, !eligible.isEmpty,
              eligible.allSatisfy({ (0..<labelCount).contains($0) }),
              windows.allSatisfy({ $0.count == labelCount && $0.allSatisfy { $0.isFinite && (0...1).contains($0) } }) else {
            throw BirdError.invalidModel("acoustic scores or label alignment")
        }
        return eligible.compactMap { index -> Detection? in
            let label = labels[index]
            let parts = label.split(separator: "_", maxSplits: 1).map(String.init)
            let common = parts.count == 2 ? parts[1] : label
            let nonBirds = ["dog", "engine", "environmental", "fireworks", "gun", "noise", "siren",
                            "human non-vocal", "human vocal", "human whistle"]
            guard !nonBirds.contains(common.lowercased()) else {
                return nil
            }
            // Keep the strongest observation across the supplied independent windows.
            let score = windows.map { $0[index] }.max()!
            guard score >= scoreThreshold else { return nil }
            return Detection(index: index, scientificName: parts[0], commonName: common, score: score)
        }
        .sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        .prefix(5).map { $0 }
    }
}

public struct FilterKey: Equatable, Sendable {
    public let latitude: Float
    public let longitude: Float
    public let week: Int
    public let modelVersion: String
    public let threshold: Float

    public init(fix: LocationFix, date: Date, timeZone: TimeZone = .current) {
        latitude = Float(fix.latitude)
        longitude = Float(fix.longitude)
        week = BirdPolicy.seasonalWeek(for: date, timeZone: timeZone)
        modelVersion = BirdPolicy.modelVersion
        threshold = BirdPolicy.locationThreshold
    }
}

public struct Detection: Codable, Identifiable, Equatable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let scientificName: String
    public let commonName: String
    public let score: Float
}

public struct Identification: Codable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let week: Int
    public let detections: [Detection]
    public let modelVersion: String

    public init(id: UUID = UUID(), date: Date, week: Int, detections: [Detection]) {
        self.id = id
        self.date = date
        self.week = week
        self.detections = detections
        modelVersion = BirdPolicy.modelVersion
    }

    func mergingWindow(_ window: Identification) -> Identification {
        guard id == window.id else { return window }
        guard !window.detections.isEmpty else { return self }
        var bestBySpecies = Dictionary(uniqueKeysWithValues: detections.map { ($0.index, $0) })
        for detection in window.detections {
            if let previous = bestBySpecies[detection.index], previous.score >= detection.score { continue }
            bestBySpecies[detection.index] = detection
        }
        let combined = bestBySpecies.values.sorted {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }
        return Identification(id: id, date: date, week: week, detections: combined)
    }
}
