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
                    if model.phase.isStarting || (!model.isBusy && !showsSessionDetails) {
                        roundListenButton
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if model.isListening || showsSessionDetails {
                        VStack(spacing: 8) {
                            listenControls
                            ScrollView {
                                VStack(spacing: 12) {
                                    if let message = model.errorMessage {
                                        Text(message).font(.footnote).foregroundStyle(.orange)
                                            .accessibilityLabel("Identification blocked. \(message)")
                                    }
                                    if let result = model.result {
                                        ResultsView(result: result, showsConfidence: model.isScreenshotMode)
                                    }
                                    if let message = model.persistenceError {
                                        Text(message).font(.footnote).foregroundStyle(.orange)
                                    }
                                }
                                .frame(maxHeight: .infinity)
                            }
                        }
                    } else {
                        listenControls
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
                        if let firstDetection = result.detections.first {
                            NavigationLink {
                                ScrollView { ResultsView(result: result).padding(.horizontal, 6) }
                                    .navigationTitle("Result")
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(firstDetection.commonName)
                                    historyDate(result)
                                }
                            }
                        } else {
                            historyDate(result)
                        }
                    }
                    if let message = model.persistenceError {
                        Text(message).font(.footnote).foregroundStyle(.orange)
                    }
                    if !model.history.isEmpty || model.persistenceError != nil {
                        Button("Delete all history", role: .destructive) { confirmDelete = true }
                            .disabled(model.isBusy)
                    }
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

    private var showsSessionDetails: Bool {
        model.errorMessage != nil || model.result?.detections.isEmpty == false || model.persistenceError != nil
    }

    private func historyDate(_ result: Identification) -> some View {
        Text(result.date, format: .dateTime.month().day().hour().minute())
            .font(.caption2).foregroundStyle(.secondary)
    }

    private var roundListenButton: some View {
        let isStarting = model.phase.isStarting
        return Button(action: model.listen) {
            Group {
                if isStarting {
                    ProgressView()
                } else {
                    Text("Listen")
                        .font(.title3.weight(.semibold))
                }
            }
            .frame(width: 104, height: 104)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .tint(.green)
        .disabled(isStarting)
        .accessibilityLabel(isStarting ? Text("Preparing to listen") : Text("Listen"))
    }

    private var listenControls: some View {
        VStack(spacing: 8) {
            if model.isBusy {
                if model.isListening {
                    Button(role: .destructive, action: model.cancel) {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .accessibilityHint("Stops microphone capture and location updates")
                } else {
                    if model.phase == .stopping {
                        Text("Stopping").font(.headline).multilineTextAlignment(.center)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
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
    var showsConfidence = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(result.detections) { detection in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(detection.commonName).font(.headline)
                        if showsConfidence {
                            let confidence = detection.score.formatted(.percent.precision(.fractionLength(0)))
                            Spacer(minLength: 4)
                            Text(confidence)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                                .accessibilityLabel("Confidence: \(confidence)")
                        }
                    }
                    Text(detection.scientificName).font(.caption2).italic().foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
