import Foundation
import HealthKit

/// Reads Apple Health (fed by the Apple Watch) and pushes snapshots to
/// PulseView. Push triggers, in order of liveness:
///   1. HKObserverQuery + background delivery (heart rate, workouts,
///      sleep, steps) — iOS throttles these; heart rate in particular
///      is NOT truly real-time in the background outside a workout.
///   2. BGAppRefreshTask, roughly every 30+ minutes as iOS allows.
///   3. A 5-minute timer while the app is in the foreground.
///   4. Manual "Sync now".
@MainActor
final class HealthManager: ObservableObject {
    static let shared = HealthManager()

    @Published var currentHeartRate: Int?
    @Published var lastSync: Date?
    @Published var lastError: String?
    @Published var isAuthorized = false
    @Published var isSyncing = false

    private let store = HKHealthStore()
    private var observerQueries: [HKObserverQuery] = []
    private var foregroundTimer: Timer?
    private var lastPushAt: Date = .distantPast
    /// Observer queries can fire in bursts; don't push more than 1/min
    /// unless forced.
    private let minPushInterval: TimeInterval = 60

    private var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [HKObjectType.workoutType()]
        for id: HKQuantityTypeIdentifier in [
            .heartRate, .stepCount, .activeEnergyBurned,
            .heartRateVariabilitySDNN, .restingHeartRate,
        ] {
            if let t = HKObjectType.quantityType(forIdentifier: id) { types.insert(t) }
        }
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            types.insert(sleep)
        }
        return types
    }

    private init() {
        lastSync = SyncService.shared.lastSync
    }

    // MARK: - Authorization

    func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            lastError = "Health data is not available on this device."
            return
        }
        do {
            try await store.requestAuthorization(toShare: [], read: readTypes)
            isAuthorized = true
            startObservers()
            await syncNow(force: true)
        } catch {
            lastError = "HealthKit authorization failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Observers / background delivery

    func startObservers() {
        guard observerQueries.isEmpty else { return }
        let watched: [(HKObjectType, HKUpdateFrequency)] = [
            (HKObjectType.quantityType(forIdentifier: .heartRate)!, .immediate),
            (HKObjectType.workoutType(), .immediate),
            (HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!, .hourly),
            (HKObjectType.quantityType(forIdentifier: .stepCount)!, .hourly),
        ]
        for (type, frequency) in watched {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { [weak self] _, completion, error in
                // Must call completion or iOS stops delivering.
                completion()
                guard error == nil else { return }
                Task { @MainActor in await self?.syncNow() }
            }
            store.execute(query)
            observerQueries.append(query)
            store.enableBackgroundDelivery(for: type, frequency: frequency) { _, _ in }
        }
    }

    func startForegroundTimer() {
        stopForegroundTimer()
        foregroundTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow() }
        }
    }

    func stopForegroundTimer() {
        foregroundTimer?.invalidate()
        foregroundTimer = nil
    }

    // MARK: - Sync

    func syncNow(force: Bool = false) async {
        if !force && Date().timeIntervalSince(lastPushAt) < minPushInterval { return }
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let payload = try await collectPayload()
            try await SyncService.shared.push(payload)
            lastPushAt = Date()
            lastSync = SyncService.shared.lastSync
            currentHeartRate = payload.heartRate?.bpm ?? currentHeartRate
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Payload collection

    private func collectPayload() async throws -> AppleHealthPayload {
        var payload = AppleHealthPayload(sentAt: Date())
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: Date())

        if let hr = try await latestQuantity(.heartRate, unit: HKUnit.count().unitDivided(by: .minute())) {
            payload.heartRate = .init(bpm: Int(hr.value.rounded()), at: hr.date)
        }
        if let steps = try await cumulativeSum(.stepCount, unit: .count(), since: startOfToday) {
            payload.stepsToday = Int(steps.rounded())
        }
        if let kcal = try await cumulativeSum(.activeEnergyBurned, unit: .kilocalorie(), since: startOfToday) {
            payload.activeEnergyKcal = kcal
        }
        if let rhr = try await latestQuantity(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute())) {
            payload.restingHeartRateBpm = Int(rhr.value.rounded())
        }

        let hrv = try await hrvLatestAndBaseline()
        payload.hrvMs = hrv.latest
        payload.hrvBaselineMs = hrv.baseline

        let sleep = try await sleepSummary()
        payload.sleep = sleep.lastNight
        payload.sleep7NightAvgMin = sleep.sevenNightAvgMin

        let workouts = try await workoutsThisWeek()
        payload.workoutsToday = workouts.today
        payload.workoutsThisWeek = workouts.weekCount

        return payload
    }

    // MARK: - HealthKit query helpers

    private func latestQuantity(_ id: HKQuantityTypeIdentifier, unit: HKUnit) async throws -> (value: Double, date: Date)? {
        guard let type = HKObjectType.quantityType(forIdentifier: id) else { return nil }
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let samples: [HKQuantitySample] = try await sampleQuery(
            type: type, predicate: nil, limit: 1, sortDescriptors: [sort])
        guard let s = samples.first else { return nil }
        return (s.quantity.doubleValue(for: unit), s.endDate)
    }

    private func cumulativeSum(_ id: HKQuantityTypeIdentifier, unit: HKUnit, since: Date) async throws -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: id) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: since, end: Date(), options: .strictStartDate)
        return try await withCheckedThrowingContinuation { cont in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate,
                                          options: .cumulativeSum) { _, stats, error in
                if let error { cont.resume(throwing: error); return }
                cont.resume(returning: stats?.sumQuantity()?.doubleValue(for: unit))
            }
            store.execute(query)
        }
    }

    private func sampleQuery<T: HKSample>(type: HKSampleType, predicate: NSPredicate?,
                                          limit: Int, sortDescriptors: [NSSortDescriptor]?) async throws -> [T] {
        try await withCheckedThrowingContinuation { cont in
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: limit, sortDescriptors: sortDescriptors) { _, samples, error in
                if let error { cont.resume(throwing: error); return }
                cont.resume(returning: (samples as? [T]) ?? [])
            }
            store.execute(query)
        }
    }

    /// Latest SDNN sample + baseline = mean of daily-average SDNN over
    /// the prior 7 days (today excluded), mirroring the server formula.
    private func hrvLatestAndBaseline() async throws -> (latest: Double?, baseline: Double?) {
        guard let type = HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN) else {
            return (nil, nil)
        }
        let cal = Calendar.current
        let since = cal.date(byAdding: .day, value: -8, to: cal.startOfDay(for: Date()))!
        let predicate = HKQuery.predicateForSamples(withStart: since, end: Date(), options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let samples: [HKQuantitySample] = try await sampleQuery(
            type: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: [sort])
        guard let first = samples.first else { return (nil, nil) }
        let latest = first.quantity.doubleValue(for: .secondUnit(with: .milli))

        var byDay: [Date: [Double]] = [:]
        for s in samples {
            byDay[cal.startOfDay(for: s.endDate), default: []]
                .append(s.quantity.doubleValue(for: .secondUnit(with: .milli)))
        }
        let today = cal.startOfDay(for: Date())
        let dailyAvgs = byDay.filter { $0.key < today }
            .sorted { $0.key > $1.key }.prefix(7)
            .map { $0.value.reduce(0, +) / Double($0.value.count) }
        let baseline = dailyAvgs.isEmpty ? nil
            : dailyAvgs.reduce(0, +) / Double(dailyAvgs.count)
        return (latest, baseline)
    }

    /// Last night's sleep + 7-night average. Sleep samples are grouped
    /// into clusters (gap > 1h splits); a cluster with >= 2h asleep is
    /// a "night". Stages: core/unspecified -> light, deep, REM, awake.
    private func sleepSummary() async throws -> (lastNight: AppleHealthPayload.Sleep?, sevenNightAvgMin: Int?) {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return (nil, nil)
        }
        let cal = Calendar.current
        let since = cal.date(byAdding: .day, value: -8, to: Date())!
        let predicate = HKQuery.predicateForSamples(withStart: since, end: Date(), options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let samples: [HKCategorySample] = try await sampleQuery(
            type: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: [sort])
        guard !samples.isEmpty else { return (nil, nil) }

        struct Cluster {
            var start: Date; var end: Date
            var deep = 0.0, light = 0.0, rem = 0.0, awake = 0.0
            var asleepMin: Double { deep + light + rem }
        }
        var clusters: [Cluster] = []
        for s in samples {
            let mins = s.endDate.timeIntervalSince(s.startDate) / 60
            if var last = clusters.last, s.startDate.timeIntervalSince(last.end) <= 3600 {
                last.end = max(last.end, s.endDate)
                switch HKCategoryValueSleepAnalysis(rawValue: s.value) {
                case .asleepDeep: last.deep += mins
                case .asleepREM: last.rem += mins
                case .awake: last.awake += mins
                case .asleepCore, .asleepUnspecified: last.light += mins
                default: break // inBed etc. — not counted
                }
                clusters[clusters.count - 1] = last
            } else {
                var c = Cluster(start: s.startDate, end: s.endDate)
                switch HKCategoryValueSleepAnalysis(rawValue: s.value) {
                case .asleepDeep: c.deep = mins
                case .asleepREM: c.rem = mins
                case .awake: c.awake = mins
                case .asleepCore, .asleepUnspecified: c.light = mins
                default: break
                }
                clusters.append(c)
            }
        }

        // Nights: >= 2h asleep, one per wake date (longest wins).
        var nightsByDate: [Date: Cluster] = [:]
        for c in clusters where c.asleepMin >= 120 {
            let day = cal.startOfDay(for: c.end)
            if let existing = nightsByDate[day], existing.asleepMin >= c.asleepMin { continue }
            nightsByDate[day] = c
        }
        let nights = nightsByDate.values.sorted { $0.end > $1.end }
        guard let last = nights.first else { return (nil, nil) }

        let sleep = AppleHealthPayload.Sleep(
            bedtime: last.start, wake: last.end,
            minutesAsleep: Int(last.asleepMin.rounded()),
            stagesMin: .init(deep: Int(last.deep.rounded()),
                             light: Int(last.light.rounded()),
                             rem: Int(last.rem.rounded()),
                             awake: Int(last.awake.rounded())))
        let recent = nights.prefix(7)
        let avg = Int((recent.reduce(0) { $0 + $1.asleepMin } / Double(recent.count)).rounded())
        return (sleep, avg)
    }

    private func workoutsThisWeek() async throws -> (today: [AppleHealthPayload.Workout], weekCount: Int) {
        let cal = Calendar.current
        let now = Date()
        // Monday-start week, matching the server's _week_bounds.
        let weekday = cal.component(.weekday, from: now) // 1 = Sunday
        let daysSinceMonday = (weekday + 5) % 7
        let weekStart = cal.date(byAdding: .day, value: -daysSinceMonday,
                                 to: cal.startOfDay(for: now))!
        let predicate = HKQuery.predicateForSamples(withStart: weekStart, end: now,
                                                    options: .strictStartDate)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let workouts: [HKWorkout] = try await sampleQuery(
            type: HKObjectType.workoutType(), predicate: predicate,
            limit: HKObjectQueryNoLimit, sortDescriptors: [sort])

        var today: [AppleHealthPayload.Workout] = []
        for w in workouts where cal.isDateInToday(w.startDate) {
            today.append(AppleHealthPayload.Workout(
                type: String(describing: w.workoutActivityType),
                name: w.workoutActivityType.displayName,
                start: w.startDate,
                durationSeconds: Int(w.duration.rounded()),
                caloriesKcal: w.totalEnergyBurned?.doubleValue(for: .kilocalorie()),
                avgHr: await averageHeartRate(during: w)))
        }
        return (today, workouts.count)
    }

    private func averageHeartRate(during workout: HKWorkout) async -> Int? {
        guard let type = HKObjectType.quantityType(forIdentifier: .heartRate) else { return nil }
        let predicate = HKQuery.predicateForObjects(from: workout)
        let result: Double? = try? await withCheckedThrowingContinuation { cont in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate,
                                          options: .discreteAverage) { _, stats, error in
                if let error { cont.resume(throwing: error); return }
                cont.resume(returning: stats?.averageQuantity()?
                    .doubleValue(for: HKUnit.count().unitDivided(by: .minute())))
            }
            store.execute(query)
        }
        return result.map { Int($0.rounded()) }
    }
}

extension HKWorkoutActivityType {
    var displayName: String {
        switch self {
        case .traditionalStrengthTraining: return "Strength Training"
        case .functionalStrengthTraining: return "Functional Strength"
        case .running: return "Run"
        case .walking: return "Walk"
        case .cycling: return "Cycle"
        case .swimming: return "Swim"
        case .highIntensityIntervalTraining: return "HIIT"
        case .yoga: return "Yoga"
        case .coreTraining: return "Core Training"
        case .elliptical: return "Elliptical"
        case .rowing: return "Row"
        case .stairClimbing: return "Stair Climb"
        case .mixedCardio: return "Mixed Cardio"
        case .basketball: return "Basketball"
        case .soccer: return "Soccer"
        default: return "Workout"
        }
    }
}
