import Foundation
import XCTest
@testable import BirdCore

final class AudioWindowTests: XCTestCase {
    func testFragmentedWindowsPreserveEverySampleAndBoundMemory() throws {
        var buffer = AudioWindowBuffer()
        let count = AudioWindowBuffer.sampleCount
        let source = (0..<(count * 3 + 17)).map { Float($0) / Float(count) }
        var output: [Float] = []
        let date = Date()
        for start in stride(from: 0, to: source.count, by: 4096) {
            let chunk = Array(source[start..<min(source.count, start + 4096)])
            let window = try chunk.withUnsafeBufferPointer { try buffer.append($0, at: date) }
            XCTAssertLessThan(buffer.bufferedCount, count)
            if let window {
                XCTAssertEqual(window.samples.count, count)
                XCTAssertEqual(window.date, date)
                output.append(contentsOf: window.samples)
            }
        }
        XCTAssertEqual(output, Array(source.prefix(count * 3)))
        XCTAssertEqual(buffer.bufferedCount, 17)
    }

    func testLongSessionRetainsOnlyPartialWindow() throws {
        var buffer = AudioWindowBuffer()
        let chunk = Array(repeating: Float(0.25), count: 4800)
        var windows = 0
        for _ in 0..<3000 {
            if try chunk.withUnsafeBufferPointer({ try buffer.append($0, at: Date()) }) != nil { windows += 1 }
            XCTAssertLessThan(buffer.bufferedCount, AudioWindowBuffer.sampleCount)
        }
        XCTAssertEqual(windows, 100)
        XCTAssertEqual(buffer.bufferedCount, 0)
    }

    func testInvalidAudioDoesNotEnterBuffer() throws {
        var buffer = AudioWindowBuffer()
        for samples in [[Float.nan], Array(repeating: Float(0), count: AudioWindowBuffer.sampleCount + 1)] {
            XCTAssertThrowsError(try samples.withUnsafeBufferPointer { try buffer.append($0, at: Date()) })
            XCTAssertEqual(buffer.bufferedCount, 0)
        }
    }
}
