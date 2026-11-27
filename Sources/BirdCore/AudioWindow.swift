import Foundation

public struct AudioWindow: Sendable {
    public let samples: [Float]
    public let date: Date
}

/// Assembles model-sized windows without retaining a session's audio.
public struct AudioWindowBuffer {
    public static let sampleCount = 144_000
    public private(set) var bufferedCount = 0
    private var samples: [Float] = []

    public init() {
        samples.reserveCapacity(Self.sampleCount)
    }

    public mutating func append(_ input: UnsafeBufferPointer<Float>, at date: Date) throws -> AudioWindow? {
        guard input.count <= Self.sampleCount, input.allSatisfy(\.isFinite) else {
            throw BirdError.capture("The microphone supplied an invalid audio buffer. Stop and retry.")
        }
        let needed = Self.sampleCount - samples.count
        samples.append(contentsOf: input.prefix(needed))
        guard samples.count == Self.sampleCount else {
            bufferedCount = samples.count
            return nil
        }
        let window = AudioWindow(samples: samples, date: date)
        samples = []
        samples.reserveCapacity(Self.sampleCount)
        samples.append(contentsOf: input.dropFirst(needed))
        bufferedCount = samples.count
        return window
    }
}
