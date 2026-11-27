import SwiftUI

@main
struct BirdNETWatchApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    model.setSceneActive(phase == .active)
                    if phase == .background { model.sceneDidEnterBackground() }
                }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var confirmDelete = false

    var body: some View {
        TabView(selection: $model.selectedTab) {
            NavigationStack {
                Group {
                    if model.errorMessage != nil || model.result != nil || model.persistenceError != nil {
                        VStack(spacing: 8) {
                            listenControls
                            ScrollView {
                                VStack(spacing: 12) {
                                    if let message = model.errorMessage {
                                        Text(message).font(.footnote).foregroundStyle(.orange)
                                            .accessibilityLabel("Identification blocked. \(message)")
                                    }
                                    if let result = model.result {
                                        ResultsView(result: result)
                                    }
                                    if let message = model.persistenceError {
                                        Text(message).font(.footnote).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    } else {
                        ViewThatFits(in: .vertical) {
                            VStack(spacing: 16) {
                                Image(systemName: model.phase == .recording ? "waveform" : "bird.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(.green)
                                    .accessibilityHidden(true)
                                listenControls
                            }
                            listenControls
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(.horizontal, 4)
                .navigationTitle("")
            }
            .tabItem { Label("Listen", systemImage: "mic") }
            .tag(0)
            NavigationStack {
                List {
                    if model.history.isEmpty {
                        Text("No saved identifications yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.history) { result in
                        NavigationLink {
                            ScrollView { ResultsView(result: result).padding(.horizontal, 6) }
                                .navigationTitle("Result")
                        } label: {
                            VStack(alignment: .leading) {
                                Text(result.detections.first?.commonName ?? "No confident match")
                                Text(result.date, format: .dateTime.month().day().hour().minute())
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message = model.persistenceError {
                        Text(message).font(.footnote).foregroundStyle(.orange)
                    }
                    if !model.history.isEmpty || model.persistenceError != nil {
                        Button("Delete all history", role: .destructive) { confirmDelete = true }
                            .disabled(model.isBusy)
                    }
                    NavigationLink("About & privacy") { AboutView() }
                }
                .navigationTitle("History")
                .confirmationDialog("Delete all local history?", isPresented: $confirmDelete) {
                    Button("Delete all", role: .destructive) { model.clearHistory() }
                }
            }
            .tabItem { Label("History", systemImage: "clock") }
            .tag(1)
        }
        .onAppear { model.setViewReady(true) }
        .onDisappear { model.setViewReady(false) }
    }

    private var listenControls: some View {
        VStack(spacing: 8) {
            if model.isBusy {
                Text(model.phase.rawValue).font(.headline).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.updatesFrequently)
                if model.isListening {
                    Button(role: .destructive, action: model.cancel) {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .accessibilityHint("Stops microphone capture and location updates")
                } else {
                    ProgressView()
                    Button("Cancel", role: .cancel) { model.cancel() }
                }
            } else {
                Button(action: model.listen) {
                    Label(model.errorMessage == nil ? "Listen" : "Retry", systemImage: "mic.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
        }
    }
}

struct ResultsView: View {
    let result: Identification

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Results").font(.headline)
            if result.detections.isEmpty {
                Text("No confident match")
                Text("Try again nearer the bird, away from wind and voices.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(result.detections) { detection in
                VStack(alignment: .leading, spacing: 2) {
                    Text(detection.commonName).font(.headline)
                    Text(detection.scientificName).font(.caption2).italic().foregroundStyle(.secondary)
                    Text("Model score \(detection.score, format: .number.precision(.fractionLength(3)))")
                        .font(.caption)
                }
                .accessibilityElement(children: .combine)
            }
            Text("Location + season filtered · week \(result.week)")
                .font(.caption2).foregroundStyle(.secondary)
            Text("Scores are not probabilities. Identification may be wrong.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Siri shortcut").font(.headline)
                Text("Use the “Identify a bird” action in Shortcuts or ask Siri to identify a bird with this app. The shortcut opens the same Listen flow. Microphone and a usable location are still required. Siri recognition and shortcut availability depend on your Watch settings and language.")
                Text("On your Watch").font(.headline)
                Text("Audio, location and inference stay on this Watch. No account, upload, analytics or model download. Location acquisition may depend on available system location services.")
                Text("Audio stays in a small rolling memory buffer, never a recording file. History keeps the latest processed result per session, with date, seasonal week, names and scores, not coordinates or audio. History is excluded from backup; delete it here at any time.")
                Text("Start listening with this app open, then tap Stop when finished. Audio and required location updates can continue when you lower your wrist or leave the app; return for live results. Calls, Siri, route changes, unavailable location or system limits stop listening. Background inference and unlimited runtime are not guaranteed. No automatic background start, workout session or extended runtime.")
                Text("BirdNET v2.4").font(.headline)
                Text("Models by Stefan Kahl and the BirdNET team, Cornell Lab of Ornithology and Chemnitz University of Technology. Kahl, Wood, Eibl & Klinck (2021), Ecological Informatics 61, 101236.")
                Text("CC BY-NC-SA 4.0. Noncommercial use only. Converted models retain this license. Changes: Core ML FP32 conversion and equivalent Swift preprocessing; no retraining.")
                Text("License: creativecommons.org/licenses/by-nc-sa/4.0/\nSource: github.com/birdnet-team/BirdNET-Analyzer\nConversion source: github.com/joelhawksley/birdnet-apple-watch")
                Text("See bundled MODEL-NOTICE.md and CC-BY-NC-SA-4.0.txt for attribution and full terms. Not an official BirdNET app.")
                NavigationLink("Model notice") { LicenseView(name: "MODEL-NOTICE", fileExtension: "md") }
                NavigationLink("Full model license") { LicenseView(name: "CC-BY-NC-SA-4.0", fileExtension: "txt") }
            }
            .font(.footnote)
        }
        .navigationTitle("About")
    }
}

struct LicenseView: View {
    let name: String
    let fileExtension: String

    var body: some View {
        ScrollView {
            Text(contents).font(.footnote)
        }
        .navigationTitle("License")
    }

    private var contents: String {
        guard let url = Bundle.main.url(forResource: name, withExtension: fileExtension) else {
            return "The bundled license is missing. Rebuild the app before distributing it."
        }
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            return "The bundled license could not be opened: \(error.localizedDescription)"
        }
    }
}
