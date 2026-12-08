import Accelerate
import Foundation

public enum FrontendError: Error {
    case invalidAssets
    case invalidAudio
}

public final class SpectralFrontend {
    private struct Configuration: Decodable {
        let frameLength: Int
        let frameStep: Int
        let exponent: Float
    }

    private struct Band {
        let configuration: Configuration
        let window: [Float]
        let mel: [Float]
        let fft: FFTSetup
    }

    private let bands: [Band]

    public init(directory: URL) throws {
        let config = try JSONDecoder().decode(
            [Configuration].self, from: Data(contentsOf: directory.appendingPathComponent("frontend.json"))
        )
        guard config.count == 2 else { throw FrontendError.invalidAssets }
        var loaded: [Band] = []
        do {
            for (index, item) in config.enumerated() {
                let expectedLength = index == 0 ? 2048 : 1024
                let expectedStep = index == 0 ? 278 : 280
                guard item.frameLength == expectedLength, item.frameStep == expectedStep,
                      item.exponent.isFinite, item.exponent > 0, item.exponent < 1 else {
                    throw FrontendError.invalidAssets
                }
                let window = try Self.floats(directory.appendingPathComponent("hann\(index).bin"))
                let mel = try Self.floats(directory.appendingPathComponent("mel\(index).bin"))
                guard window.count == item.frameLength,
                      mel.count == (item.frameLength / 2 + 1) * 96,
                      let fft = vDSP_create_fftsetup(vDSP_Length(log2(Double(item.frameLength))), FFTRadix(kFFTRadix2)) else {
                    throw FrontendError.invalidAssets
                }
                loaded.append(Band(configuration: item, window: window, mel: mel, fft: fft))
            }
        } catch {
            loaded.forEach { vDSP_destroy_fftsetup($0.fft) }
            throw error
        }
        bands = loaded
    }

    deinit {
        bands.forEach { vDSP_destroy_fftsetup($0.fft) }
    }

    public static func floats(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard data.count % 4 == 0 else { throw FrontendError.invalidAssets }
        return data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 4).map {
                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)))
            }

        }
    }

    public static func metadata(latitude: Float, longitude: Float, week: Float) -> [Float] {
        let positions = [(latitude + 90) / 180, (longitude + 180) / 360, (week - 1) / 48]
        let pi = Float(Double.pi)
        let tau = Float(2 * Double.pi)
        let scale = sqrtf(2)
        return positions.enumerated().flatMap { axis, position in
            (0..<48).map { offset in
                let phase = Float(offset) * pi / 48
                let encoded = scale * sinf(tau * position + phase)
                return axis == 2 && !(week > 0 && week < 49) ? 0 : encoded
            }
        }
    }

    /// TensorFlow layout [1, 96, 511, 2]. The original casts complex STFT
    /// to float BEFORE mel projection; magnitude/power FFT is not equivalent.
    public func spectrogram(_ samples: [Float]) throws -> [Float] {
        guard samples.count == 144_000, samples.allSatisfy(\.isFinite),
              let minimum = samples.min(), let maximum = samples.max() else {
            throw FrontendError.invalidAudio
        }
        let divisor = maximum - minimum + 0.000001
        let normalized = samples.map { (($0 - minimum) / divisor - 0.5) * 2 }
        var output = [Float](repeating: 0, count: 96 * 511 * 2)
        for (bandIndex, band) in bands.enumerated() {
            let n = band.configuration.frameLength
            let bins = n / 2 + 1
            var spectra = [Float](repeating: 0, count: 511 * bins)
            var real = [Float](repeating: 0, count: n)
            var imaginary = [Float](repeating: 0, count: n)
            for frame in 0..<511 {
                let start = frame * band.configuration.frameStep
                for j in 0..<n {
                    real[j] = normalized[start + j] * band.window[j]
                    imaginary[j] = 0
                }
                real.withUnsafeMutableBufferPointer { r in
                    imaginary.withUnsafeMutableBufferPointer { i in
                        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                        vDSP_fft_zip(band.fft, &split, 1, vDSP_Length(log2(Double(n))), FFTDirection(FFT_FORWARD))
                    }
                }
                spectra.replaceSubrange((frame * bins)..<((frame + 1) * bins), with: real.prefix(bins))
            }
            var mel = [Float](repeating: 0, count: 511 * 96)
            vDSP_mmul(spectra, 1, band.mel, 1, &mel, 1, 511, 96, vDSP_Length(bins))
            for frame in 0..<511 {
                for bin in 0..<96 {
                    let value = mel[frame * 96 + bin]
                    output[((95 - bin) * 511 + frame) * 2 + bandIndex] =
                        powf(value * value, band.configuration.exponent)
                }
            }
        }
        guard output.allSatisfy(\.isFinite) else { throw FrontendError.invalidAudio }
        return output
    }
}
