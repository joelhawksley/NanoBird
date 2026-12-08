import Foundation

@main
struct FrontendCheck {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 6, args[1] == "--metadata",
           let lat = Float(args[2]), let lon = Float(args[3]), let week = Float(args[4]) {
            let output = SpectralFrontend.metadata(latitude: lat, longitude: lon, week: week)
            try output.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: args[5])) }
            return
        }
        guard args.count == 4 else {
            fatalError("Usage: frontend-check MODEL_DIRECTORY PCM_INPUT SPECTROGRAM_OUTPUT")
        }
        let frontend = try SpectralFrontend(directory: URL(fileURLWithPath: args[1]))
        let waveform = try SpectralFrontend.floats(URL(fileURLWithPath: args[2]))
        let output = try frontend.spectrogram(waveform)
        try output.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: args[3])) }
    }
}
