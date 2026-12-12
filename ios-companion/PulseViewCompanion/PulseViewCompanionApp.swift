import SwiftUI
import BackgroundTasks

@main
struct PulseViewCompanionApp: App {
    @StateObject private var health = HealthManager.shared
    @Environment(\.scenePhase) private var scenePhase

    static let refreshTaskID = "com.joelkamalando.pulseviewcompanion.refresh"

    init() {
        // Periodic background refresh; iOS decides actual timing
        // (typically 30+ min apart, budget-based).
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.refreshTaskID, using: nil
        ) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Self.scheduleRefresh()
            let work = Task { @MainActor in
                await HealthManager.shared.syncNow()
                refresh.setTaskCompleted(success: true)
            }
            refresh.expirationHandler = { work.cancel() }
        }
    }

    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(health)
                .task {
                    // Re-arm observers on every launch; background
                    // delivery relaunches the app for observer queries.
                    health.startObservers()
                    await health.syncNow()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                health.startForegroundTimer()
                Task { await health.syncNow() }
            case .background:
                health.stopForegroundTimer()
                Self.scheduleRefresh()
            default:
                break
            }
        }
    }
}
