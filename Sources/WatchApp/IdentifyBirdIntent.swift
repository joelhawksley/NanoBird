import AppIntents

struct IdentifyBirdIntent: AppIntent {
    static var title: LocalizedStringResource = "Identify a bird"
    static var description = IntentDescription("Open Name That Bird and start a short identification with required microphone and location access.")
    static var openAppWhenRun: Bool { true }

    @available(watchOS 26.0, *)
    static var supportedModes: IntentModes { .foreground }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.requestFromSiri()
        return .result()
    }
}

struct BirdAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: IdentifyBirdIntent(),
            phrases: [
                "\(.applicationName)",
                "Identify a bird with \(.applicationName)",
                "Start listening with \(.applicationName)"
            ],
            shortTitle: "Identify a bird",
            systemImageName: "bird.fill"
        )
    }
}
