import SwiftUI
import PeriscopIQ

@main
struct Onboarding: App {
    init() {
        var options = Options()
        options.environment = .debug
        options.privacyMode = .zeroId
        options.testMode = true
        options.debug = true // Always capture only, including Release builds.
        options.debugLogging = true
        options.endpoint = URL(string: "https://offline.invalid/v1/ingest")
        options.automaticEvents = AutomaticEvents(launch: false, foreground: false)
        PeriscopIQ.configure(appID: "app_example01", ingestKey: "fixture", options: options)
    }

    var body: some Scene {
        WindowGroup { Walkthrough() }
    }
}

struct Walkthrough: View {
    private let events = ["onboarding.started", "tutorial.completed", "first_export.completed"]
    private let actions = ["Start onboarding", "Complete tutorial", "Complete first export"]
    @State private var next = 0
    @State private var enabled = true
    @State private var updating = false

    private func advance() {
        guard next < events.count, enabled, !updating else { return }
        PeriscopIQ.event(events[next])
        next += 1
    }

    var body: some View {
        VStack(spacing: 24) {
            Text("First export").font(.largeTitle.bold())
            Text("Zero-ID · Local capture only")
            ForEach(events.indices, id: \.self) { index in
                Label(actions[index], systemImage: index < next ? "checkmark.circle.fill" : "circle")
            }
            if next < events.count {
                Button(actions[next], action: advance)
                    .buttonStyle(.borderedProminent)
                    .disabled(!enabled || updating)
            } else {
                Text("Complete. These are three events from this run.")
            }
            Button(enabled ? "Opt out" : "Opt in") {
                updating = true
                Task {
                    if enabled { await PeriscopIQ.optOut() } else { await PeriscopIQ.optIn() }
                    next = 0
                    enabled.toggle()
                    updating = false
                }
            }.disabled(updating)
        }
        .padding()
        .task {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--offline-smoke") {
                for _ in events { advance() }
                await PeriscopIQ.flush()
                await PeriscopIQ.optOut()
                PeriscopIQ.event("ignored")
                await PeriscopIQ.flush()
                enabled = false
                print("Offline run completed: \(next) steps")
            }
            #endif
        }
    }
}
