import Foundation

/// JSON payload pushed to PulseView's POST /api/apple-health.
/// Field names must match server.py's _clean_apple_payload whitelist.
struct AppleHealthPayload: Encodable {
    struct HeartRate: Encodable {
        let bpm: Int
        let at: Date
    }

    struct Sleep: Encodable {
        struct StagesMin: Encodable {
            let deep: Int
            let light: Int
            let rem: Int
            let awake: Int
        }
        let bedtime: Date
        let wake: Date
        let minutesAsleep: Int
        let stagesMin: StagesMin

        enum CodingKeys: String, CodingKey {
            case bedtime, wake
            case minutesAsleep = "minutes_asleep"
            case stagesMin = "stages_min"
        }
    }

    struct Workout: Encodable {
        let type: String
        let name: String
        let start: Date
        let durationSeconds: Int
        let caloriesKcal: Double?
        let avgHr: Int?

        enum CodingKeys: String, CodingKey {
            case type, name, start
            case durationSeconds = "duration_seconds"
            case caloriesKcal = "calories_kcal"
            case avgHr = "avg_hr"
        }
    }

    let sentAt: Date
    var heartRate: HeartRate?
    var stepsToday: Int?
    var activeEnergyKcal: Double?
    var restingHeartRateBpm: Int?
    var hrvMs: Double?
    var hrvBaselineMs: Double?
    var sleep: Sleep?
    var sleep7NightAvgMin: Int?
    var workoutsToday: [Workout]?
    var workoutsThisWeek: Int?

    enum CodingKeys: String, CodingKey {
        case sentAt = "sent_at"
        case heartRate = "heart_rate"
        case stepsToday = "steps_today"
        case activeEnergyKcal = "active_energy_kcal"
        case restingHeartRateBpm = "resting_heart_rate_bpm"
        case hrvMs = "hrv_ms"
        case hrvBaselineMs = "hrv_baseline_ms"
        case sleep
        case sleep7NightAvgMin = "sleep_7night_avg_min"
        case workoutsToday = "workouts_today"
        case workoutsThisWeek = "workouts_this_week"
    }
}

/// Settings + HTTP push to the PulseView server.
///
/// The access key lives in UserDefaults: acceptable for a personal,
/// single-user app; move to Keychain if that ever changes.
final class SyncService {
    static let shared = SyncService()

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let serverURL = "pulseview.serverURL"
        static let accessKey = "pulseview.accessKey"
        static let lastSync = "pulseview.lastSync"
    }

    var serverURL: String {
        get { defaults.string(forKey: Keys.serverURL) ?? "https://pulseview.onrender.com" }
        set { defaults.set(newValue, forKey: Keys.serverURL) }
    }

    var accessKey: String {
        get { defaults.string(forKey: Keys.accessKey) ?? "" }
        set { defaults.set(newValue, forKey: Keys.accessKey) }
    }

    var lastSync: Date? {
        get { defaults.object(forKey: Keys.lastSync) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastSync) }
    }

    enum SyncError: LocalizedError {
        case badURL
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .badURL: return "Server URL is not valid."
            case .http(let code, let body): return "Server replied HTTP \(code): \(body)"
            }
        }
    }

    func push(_ payload: AppleHealthPayload) async throws {
        let base = serverURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/api/apple-health") else {
            throw SyncError.badURL
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !accessKey.isEmpty {
            request.setValue(accessKey, forHTTPHeaderField: "X-PulseView-Key")
        }
        request.httpBody = try encoder.encode(payload)
        request.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw SyncError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        lastSync = Date()
    }
}
