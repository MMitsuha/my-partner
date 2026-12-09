import Foundation
import HealthKit
import Observation

/// Reads step counts, sleep and workouts from HealthKit after system authorization.
@MainActor @Observable
final class HealthTool {
    struct DayValue: Sendable {
        let date: String
        let value: Double
    }

    struct WorkoutRow: Sendable {
        let type: String
        let start: String
        let end: String
        let minutes: Double
    }

    struct Report: Sendable {
        let metric: String
        let days: [DayValue]
        let total: Double?
        let workouts: [WorkoutRow]
    }

    nonisolated static let name = "read_health_summary"
    nonisolated static let defaultDays = 7
    nonisolated static let maxDays = 30
    private static let preference = "healthToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let summary: ((String, Int) async throws -> Report)?

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.preference) }
    }

    init(defaults: UserDefaults, summary: ((String, Int) async throws -> Report)? = nil) {
        self.defaults = defaults
        self.summary = summary
        isEnabled = defaults.bool(forKey: Self.preference)
    }

    static var disabled: PartnerError { PartnerError("请先在 Partner 的设置中启用健康数据读取。") }

    func run(arguments: String) async throws -> String {
        guard isEnabled else { throw Self.disabled }
        try Task.checkCancellation()
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: ["metric", "days"]),
              let metric = json["metric"] as? String, ["steps", "sleep", "workouts"].contains(metric) else {
            throw PartnerError("请提供要读取的健康数据类型：steps、sleep 或 workouts。")
        }
        let days = try Self.dayCount(json["days"])
        guard isEnabled else { throw Self.disabled }

        let report: Report
        if let summary { report = try await summary(metric, days) }
        else { report = try await Self.healthSummary(metric: metric, days: days) }
        try Task.checkCancellation()
        guard isEnabled else { throw Self.disabled }

        let payload: Item = [
            "metric": report.metric,
            "days": report.days.map { ["date": $0.date, "value": $0.value] as Item },
            "total": report.total as Any? ?? NSNull(),
            "workouts": report.workouts.map {
                ["type": $0.type, "start": $0.start, "end": $0.end, "minutes": $0.minutes] as Item
            }
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    nonisolated static func dayCount(_ value: Any?) throws -> Int {
        guard let value else { return defaultDays }
        let number: Int?
        if let typed = value as? Int { number = typed }
        else if let text = value as? String { number = Int(text) }
        else { number = nil }
        guard let number, (1...maxDays).contains(number) else {
            throw PartnerError("days 需要是 1 到 30 之间的天数。")
        }
        return number
    }

    private static func healthSummary(metric: String, days: Int) async throws -> Report {
        let store = HKHealthStore()
        let type: HKObjectType
        switch metric {
        case "steps":
            guard let steps = HKObjectType.quantityType(forIdentifier: .stepCount) else {
                throw PartnerError("此设备不支持读取步数。")
            }
            type = steps
        case "sleep":
            guard let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
                throw PartnerError("此设备不支持读取睡眠。")
            }
            type = sleep
        default:
            type = HKObjectType.workoutType()
        }
        do {
            try await store.requestAuthorization(toShare: [], read: [type])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PartnerError("健康数据授权失败，请稍后重试。")
        }
        guard store.authorizationStatus(for: type) == .sharingAuthorized else {
            throw PartnerError("请在系统设置中允许 Partner 读取健康数据，然后重试。")
        }
        try Task.checkCancellation()

        let calendar = Calendar.current
        let now = Date()
        let firstDay = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -(days - 1), to: now) ?? now)
        let lastDay = calendar.date(byAdding: .day, value: 1, to: firstDay) ?? now
        let period = HKQuery.predicateForSamples(withStart: firstDay, end: lastDay, options: .strictStartDate)
        let formatter = ISO8601DateFormatter()

        switch metric {
        case "steps":
            guard let steps = type as? HKQuantityType else { throw PartnerError("此设备不支持读取步数。") }
            var values: [DayValue] = []
            var total = 0.0
            for offset in 0..<days {
                guard let day = calendar.date(byAdding: .day, value: offset, to: firstDay) else { continue }
                let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                let predicate = HKQuery.predicateForSamples(withStart: day, end: dayEnd, options: .strictStartDate)
                let statistics: HKStatistics? = try await withCheckedThrowingContinuation { continuation in
                    let query = HKStatisticsQuery(quantityType: steps, quantitySamplePredicate: predicate,
                                                  options: .cumulativeSum) { _, statistics, error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume(returning: statistics) }
                    }
                    store.execute(query)
                }
                let value = (statistics?.sumQuantity()?.doubleValue(for: .count()) ?? 0).rounded()
                total += value
                values.append(DayValue(date: String(formatter.string(from: day).prefix(10)), value: value))
            }
            return Report(metric: metric, days: values, total: total, workouts: [])
        case "sleep":
            guard let sleep = type as? HKCategoryType else { throw PartnerError("此设备不支持读取睡眠。") }
            let samples = try await runSampleQuery(store, sleep, period)
            let asleepValues: Set<Int> = [1, 3, 4, 5] // unspecified, core, deep and REM sleep
            var minutesByDay: [Date: Double] = [:]
            for sample in samples {
                guard let category = sample as? HKCategorySample, asleepValues.contains(category.value) else { continue }
                let day = calendar.startOfDay(for: category.startDate)
                minutesByDay[day, default: 0] += category.endDate.timeIntervalSince(category.startDate) / 60
            }
            let values = minutesByDay.keys.sorted().map {
                DayValue(date: String(formatter.string(from: $0).prefix(10)),
                         value: ((minutesByDay[$0] ?? 0) / 60 * 10).rounded() / 10)
            }
            return Report(metric: metric, days: values, total: nil, workouts: [])
        default:
            guard let sampleType = type as? HKSampleType else { throw PartnerError("此设备不支持读取锻炼。") }
            let samples = try await runSampleQuery(store, sampleType, period)
            let rows = samples.compactMap { sample -> WorkoutRow? in
                guard let workout = sample as? HKWorkout else { return nil }
                return WorkoutRow(type: String(describing: workout.workoutActivityType),
                                  start: formatter.string(from: workout.startDate),
                                  end: formatter.string(from: workout.endDate),
                                  minutes: (workout.endDate.timeIntervalSince(workout.startDate) / 60 * 10).rounded() / 10)
            }
            return Report(metric: metric, days: [], total: nil, workouts: rows)
        }
    }

    private static func runSampleQuery(_ store: HKHealthStore, _ type: HKSampleType,
                                       _ predicate: NSPredicate) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                      sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: samples ?? []) }
            }
            store.execute(query)
        }
    }
}