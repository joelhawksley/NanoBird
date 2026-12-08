import Foundation
import XCTest
@testable import BirdCore

final class BirdCoreTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func date(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string)!
    }

    private func fix(latitude: Double = 42, longitude: Double = -76, accuracy: Double = 100, age: Double = 0) -> LocationFix {
        LocationFix(latitude: latitude, longitude: longitude, accuracy: accuracy,
                    timestamp: date("2024-01-01T00:00:00Z").addingTimeInterval(-age))
    }

    func testLocationQualityAndAgeFailClosed() {
        let now = date("2024-01-01T00:00:00Z")
        XCTAssertTrue(fix(latitude: 0, longitude: 0, accuracy: 1000, age: 120).isUsable(at: now))
        for item in [fix(accuracy: -1), fix(accuracy: 1001), fix(age: 120.01), fix(age: -5.01),
                     fix(latitude: .nan), fix(longitude: .infinity), fix(latitude: 91), fix(longitude: 181)] {
            XCTAssertFalse(item.isUsable(at: now))
        }
    }

    func testLeapAwareSeasonalWeeksAndYearBoundaries() {
        XCTAssertEqual(BirdPolicy.seasonalWeek(for: date("2024-01-01T00:00:00Z"), timeZone: utc), 1)
        XCTAssertEqual(BirdPolicy.seasonalWeek(for: date("2024-12-31T12:00:00Z"), timeZone: utc), 48)
        XCTAssertEqual(BirdPolicy.seasonalWeek(for: date("2023-12-31T12:00:00Z"), timeZone: utc), 48)
        XCTAssertEqual(BirdPolicy.seasonalWeek(for: date("2024-07-01T12:00:00Z"), timeZone: utc), 24)
        XCTAssertEqual(BirdPolicy.seasonalWeek(for: date("2024-01-08T12:00:00Z"), timeZone: utc), 2)
    }

    func testFilterCacheUsesExactModelInputsAndSeason() {
        let original = FilterKey(fix: fix(), date: date("2024-01-01T00:00:00Z"), timeZone: utc)
        XCTAssertEqual(original, FilterKey(fix: fix(accuracy: 20), date: date("2024-01-02T00:00:00Z"), timeZone: utc))
        XCTAssertNotEqual(original, FilterKey(fix: fix(latitude: 42.0001), date: date("2024-01-01T00:00:00Z"), timeZone: utc))
        XCTAssertNotEqual(original, FilterKey(fix: fix(), date: date("2024-01-08T12:00:00Z"), timeZone: utc))
    }

    func testEligibilityThresholdAndEmptyFilter() throws {
        var metadata = [Float](repeating: 0, count: BirdPolicy.labelCount)
        XCTAssertThrowsError(try BirdPolicy.eligibleSpecies(metadata))
        metadata[3] = 0.03
        metadata[4] = 0.02999
        XCTAssertEqual(try BirdPolicy.eligibleSpecies(metadata), [3])
        metadata[1] = .nan
        XCTAssertThrowsError(try BirdPolicy.eligibleSpecies(metadata))
    }

    func testEligibilityIsMaskNotMultiplicationAndNoFallback() throws {
        let labels = (0..<BirdPolicy.labelCount).map { "Scientific \($0)_Bird \($0)" }
        var first = [Float](repeating: 0, count: BirdPolicy.labelCount)
        var second = first
        first[1] = 0.95
        first[2] = 0.4
        second[2] = 0.7
        first[3] = 0.24999
        let ranked = try BirdPolicy.rank(windows: [first, second], eligible: [2, 3], labels: labels)
        XCTAssertEqual(ranked.map(\.index), [2])
        XCTAssertEqual(ranked[0].score, 0.7)
        XCTAssertEqual(ranked[0].commonName, "Bird 2")
        XCTAssertThrowsError(try BirdPolicy.rank(windows: [first], eligible: [], labels: labels))
        XCTAssertTrue(try BirdPolicy.rank(windows: [first], eligible: [3], labels: labels).isEmpty)
    }

    func testRejectsWrongShapesAndNonfiniteScores() {
        XCTAssertThrowsError(try BirdPolicy.rank(windows: [[.nan]], eligible: [0], labels: []))
        XCTAssertThrowsError(try BirdPolicy.eligibleSpecies([0.3]))
    }

    func testNonBirdClassesAndRankingLimit() throws {
        var labels = (0..<BirdPolicy.labelCount).map { "Scientific \($0)_Bird \($0)" }
        labels[0] = "Engine_Engine"
        labels[1] = "Human vocal_Human vocal"
        let scores = [Float](repeating: 0.8, count: BirdPolicy.labelCount)
        let ranked = try BirdPolicy.rank(windows: [scores], eligible: Set(0..<10), labels: labels)
        XCTAssertEqual(ranked.map(\.index), [2, 3, 4, 5, 6])
    }

    func testSessionKeepsMatchesAcrossQuietWindowsAndStartsFreshForNewSession() {
        let start = date("2024-01-01T00:00:00Z")
        let match = Detection(index: 1, scientificName: "Species", commonName: "Bird", score: 0.8)
        let session = Identification(date: start, week: 1, detections: [match])
        let quiet = Identification(id: session.id, date: start.addingTimeInterval(3), week: 1, detections: [])
        let retained = session.mergingWindow(quiet)
        XCTAssertEqual(retained.detections, [match])
        XCTAssertEqual(retained.date, start)
        XCTAssertTrue(retained.mergingWindow(Identification(date: quiet.date, week: 1, detections: [])).detections.isEmpty)
    }

    func testSessionKeepsDistinctSpeciesAndTheirHighestScores() {
        func detection(_ index: Int, _ score: Float) -> Detection {
            Detection(index: index, scientificName: "Species \(index)", commonName: "Bird \(index)", score: score)
        }
        let start = date("2024-01-01T00:00:00Z")
        let session = Identification(date: start, week: 1, detections: (1...5).map { detection($0, 0.8) })
        let window = Identification(id: session.id, date: start.addingTimeInterval(3), week: 1,
                                    detections: [detection(7, 0.9), detection(6, 0.8), detection(1, 0.5), detection(2, 0.9)])
        let combined = session.mergingWindow(window)
        XCTAssertEqual(combined.id, session.id)
        XCTAssertEqual(combined.detections.map(\.index), [2, 7, 1, 3, 4, 5, 6])
        XCTAssertEqual(combined.detections.map(\.score), [0.9, 0.9, 0.8, 0.8, 0.8, 0.8, 0.8])
    }

    func testMetadataEncodingAndYearlongMask() {
        let encoded = SpectralFrontend.metadata(latitude: 0, longitude: 0, week: 1)
        XCTAssertEqual(encoded.count, 144)
        XCTAssertEqual(encoded[96], 0, accuracy: 1e-6)
        let yearlong = SpectralFrontend.metadata(latitude: -33.9, longitude: 151.2, week: -1)
        XCTAssertTrue(yearlong.suffix(48).allSatisfy { $0 == 0 })
    }

    func testHistoryRoundTripRetentionAndCorruptionIsNotSilenced() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(url: directory.appendingPathComponent("history.json"))
        XCTAssertTrue(try store.load().isEmpty)
        let item = Identification(date: date("2024-01-01T00:00:00Z"), week: 1, detections: [])
        try store.save(Array(repeating: item, count: 101))
        XCTAssertEqual(try store.load().count, 100)
        let saved = try String(contentsOf: store.url, encoding: .utf8)
        XCTAssertFalse(saved.contains("latitude"))
        XCTAssertFalse(saved.contains("audio"))
        try Data("invalid".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.load())
        try store.save([])
        XCTAssertTrue(try store.load().isEmpty)
    }
}
