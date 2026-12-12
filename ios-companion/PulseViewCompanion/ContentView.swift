import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var health: HealthManager
    @State private var serverURL = SyncService.shared.serverURL
    @State private var accessKey = SyncService.shared.accessKey

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") {
                    LabeledContent("Heart rate") {
                        Text(health.currentHeartRate.map { "\($0) bpm" } ?? "—")
                    }
                    LabeledContent("Last sync") {
                        Text(health.lastSync.map {
                            $0.formatted(date: .omitted, time: .standard)
                        } ?? "never")
                    }
                    if let error = health.lastError {
                        Text(error).foregroundStyle(.red).font(.footnote)
                    }
                    Button {
                        Task { await health.syncNow(force: true) }
                    } label: {
                        if health.isSyncing {
                            ProgressView()
                        } else {
                            Text("Sync now")
                        }
                    }
                    .disabled(health.isSyncing)
                }

                Section("Apple Health") {
                    Button("Allow Health access") {
                        Task { await health.requestAuthorization() }
                    }
                    Text("Reads heart rate, steps, active energy, sleep, HRV, resting heart rate and workouts from Apple Health (your Apple Watch) and pushes them to PulseView for your glasses. Nothing is written back to Health.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("PulseView server") {
                    TextField("Server URL", text: $serverURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("Access key", text: $accessKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Save settings") {
                        SyncService.shared.serverURL = serverURL
                        SyncService.shared.accessKey = accessKey
                        Task { await health.syncNow(force: true) }
                    }
                    Text("The access key must match PULSEVIEW_KEY on the server (the same key as in your glasses URL after ?k=).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("PulseView Companion")
        }
    }
}
