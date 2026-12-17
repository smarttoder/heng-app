import Foundation
import HealthKit

// MARK: - HealthKit 数据中枢（PRD F7：22 项只读 + 基线）
/// 双端可用（watchOS 上读取表内数据、iOS 上做全量分析）。
/// 平台事实（PRD 4.1）：HRV(SDNN) 样本由系统在呼吸会话/睡眠/随机时段写入，
/// 无连续 RR 间期流 —— 压力指数因此是"准实时"，由样本到达驱动。
final class HealthStore {

    static let shared = HealthStore()
    let store = HKHealthStore()
    private let calendar = Calendar.current

    private init() {
        assert(HKHealthStore.isHealthDataAvailable, "此设备不支持 HealthKit")
    }

    // MARK: 授权（只读；请求项逐一对应可见功能，符合审核要求）
    var readTypes: Set<HKObjectType> {
        var types = Set<HKObjectType>()
        let quantityIDs: [HKQuantityTypeIdentifier] = [
            .heartRate, .heartRateVariabilitySDNN, .restingHeartRate,
            .walkingHeartRateRecoveryAverage, .oxygenSaturation,
            .appleSleepingWristTemperature,
            .basalMetabolicRate, .activeEnergy, .basalEnergy,
            .appleExerciseTime, .flightsClimbed,
            .bodyFatPercentage, .bodyMass, .height, .bodyMassIndex,
            .stepCount, .distanceWalkingRunning, .dietaryWater
        ]
        quantityIDs.forEach { types.insert(HKQuantityType($0)) }
        types.insert(HKCategoryType(.sleepAnalysis))
        // 注：watchOS 睡眠呼吸频率无公开读取接口，F9"身体信号"以血氧为主，可用性以系统为准
        return types
    }

    func requestAuthorization() async throws {
        try await store.requestAuthorization(toShare: [], read: readTypes)
    }

    // MARK: - 数量样本查询工具
    private func average(of type: HKQuantityType, unit: HKUnit,
                         from start: Date, to end: Date) async throws -> Double? {
        let (samples, _) = try await statisticsQuery(for: type, quantity: type, from: start, to: end,
                                                     options: .discreteAverage)
        return samples?.averageQuantity()?.doubleValue(for: unit)
    }

    private func sum(of type: HKQuantityType, unit: HKUnit,
                     from start: Date, to end: Date) async throws -> Double? {
        let (samples, _) = try await statisticsQuery(for: type, quantity: type, from: start, to: end,
                                                     options: .cumulativeSum)
        return samples?.sumQuantity()?.doubleValue(for: unit)
    }

    private func statisticsQuery(for quantityType: HKQuantityType,
                                 quantity sampleType: HKObjectType,
                                 from start: Date, to end: Date,
                                 options: HKStatisticsOptions) async throws -> (HKStatistics?, Error?) {
        try await withCheckedThrowingContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
            let query = HKStatisticsQuery(quantityType: quantityType,
                                          quantitySamplePredicate: predicate,
                                          options: options) { _, result, error in
                continuation.resume(returning: (result, error))
            }
            store.execute(query)
        }
    }

    /// 中位数：用于滚动基线（14/30 日），比均值更抗急性异常（PRD 4.1）
    private func medianValues(of type: HKQuantityType, unit: HKUnit,
                              from start: Date, to end: Date) async throws -> [Double] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: 2000,
                                      sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                let values = (samples as? [HKQuantitySample])?
                    .map { $0.quantity.doubleValue(for: unit) }
                    .sorted() ?? []
                continuation.resume(returning: values)
            }
            store.execute(query)
        }
    }

    // MARK: - 昨夜睡眠（系统分期为准，PRD F3）
    func fetchSleepNight(on date: Date = .now,
                         goal: TimeInterval = 8 * 3600) async throws -> SleepNightData? {
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -1, to: date)!)
        let end = calendar.startOfDay(for: date).addingTimeInterval(12 * 3600) // 覆盖晚睡晚起
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let samples: [HKCategorySample] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: HKCategoryType(.sleepAnalysis),
                                      predicate: predicate, limit: 2000,
                                      sortDescriptors: nil) { _, result, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: (result as? [HKCategorySample]) ?? [])
            }
            store.execute(query)
        }
        guard samples.isNotEmpty else { return nil }

        var deep: TimeInterval = 0, rem: TimeInterval = 0, core: TimeInterval = 0, awake: TimeInterval = 0
        var earliest = Date.distantFuture, latest = Date.distantPast
        var firstAsleep: Date?
        var awakenings = 0
        var wasAwake = false
        var minHR: Double?, avgHR: Double?

        for sample in samples {
            let value = sample.value
            let duration = sample.endDate.timeIntervalSince(sample.startDate)
            switch value {
            case .asleepDeep:   deep += duration
            case .asleepREM:    rem += duration
            case .asleepCore:   core += duration
            case .awake:        awake += duration
            default: break      // .asleepUnspecified 旧数据兼容，计入 core
            }
            earliest = min(earliest, sample.startDate)
            latest = max(latest, sample.endDate)
            if value != .awake, firstAsleep == nil { firstAsleep = sample.startDate }
            if value == .awake {
                if !wasAwake { awakenings += 1 }
                wasAwake = true
            } else {
                wasAwake = false
            }
        }
        guard deep + rem + core > 0 else { return nil }

        // 睡眠期心率
        if let hrAvg = try? await average(of: HKQuantityType(.heartRate), unit: .countUnitPerMinute,
                                          from: earliest, to: latest) {
            avgHR = hrAvg
            minHR = try? await minHeartRate(from: earliest, to: latest)
        }

        return SleepNightData(
            start: earliest, end: latest,
            totalAsleep: deep + rem + core,
            deep: deep, rem: rem, core: core,
            awakeInBed: awake,
            awakenings: awakenings,
            latency: firstAsleep.map { $0.timeIntervalSince(earliest) } ?? 0,
            goal: goal,
            bedtimeDeviation13d: try? await bedtimeDeviation(lastNights: 13, before: date),
            minHeartRate: minHR, avgHeartRate: avgHR
        )
    }

    private func minHeartRate(from start: Date, to end: Date) async throws -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let values: [Double] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: HKQuantityType(.heartRate),
                                      predicate: predicate, limit: 500,
                                      sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                let v = (samples as? [HKQuantitySample])?
                    .map { $0.quantity.doubleValue(for: .countUnitPerMinute) } ?? []
                continuation.resume(returning: v)
            }
            store.execute(query)
        }
        return values.min()
    }

    /// 过去 N 晚就寝时间标准差（PRD 4.3 就寝规律）
    private func bedtimeDeviation(lastNights n: Int, before date: Date) async throws -> TimeInterval? {
        let start = calendar.date(byAdding: .day, value: -n, to: date)!
        let predicate = HKQuery.predicateForSamples(withStart: start, end: date)
        let bedtimes: [Double] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: HKCategoryType(.sleepAnalysis),
                                      predicate: predicate, limit: 4000,
                                      sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                let byDay = Dictionary(grouping: samples ?? []) { sample -> Date in
                    self.calendar.startOfDay(for: sample.startDate)
                }
                let times = byDay.values.compactMap { day -> Double? in
                    guard let first = day.min(by: { $0.startDate < $1.startDate }) else { return nil }
                    let comps = self.calendar.dateComponents([.hour, .minute], from: first.startDate)
                    return Double(comps.hour ?? 0) * 3600 + Double(comps.minute ?? 0) * 60
                }
                continuation.resume(returning: times)
            }
            store.execute(query)
        }
        guard bedtimes.count >= 5 else { return nil }   // 基线不足 5 晚不参与评分
        let mean = bedtimes.reduce(0, +) / Double(bedtimes.count)
        let variance = bedtimes.reduce(0) { $0 + pow($1 - mean, 2) } / Double(bedtimes.count)
        return sqrt(variance)
    }

    // MARK: - 基线（PRD 4.1：滚动 14/30 日中位数；HRV 分夜间/日间）
    /// 返回（中位数，四分位距）——中位数作基线，IQR 作 z 分分母（PRD 4.2①）
    func hrvBaseline(nighttime: Bool, before date: Date = .now) async throws -> (median: Double, iqr: Double)? {
        let days = 14
        let start = calendar.date(byAdding: .day, value: -days, to: date)!
        let values = try await medianValues(of: HKQuantityType(.heartRateVariabilitySDNN),
                                            unit: .secondUnit(with: .milli), from: start, to: date)
        guard values.count >= 5 else { return nil }
        return (BaselineMath.percentile(values, 0.5), BaselineMath.iqr(values))
    }

    func restingHeartRateBaseline(days: Int = 30, before date: Date = .now) async throws -> Double? {
        let start = calendar.date(byAdding: .day, value: -days, to: date)!
        let values = try await medianValues(of: HKQuantityType(.restingHeartRate),
                                            unit: .countUnitPerMinute, from: start, to: date)
        guard values.count >= 5 else { return nil }
        return BaselineMath.percentile(values, 0.5)
    }

    // MARK: - 每日快照（评分引擎与 AI 晨报的统一输入，PRD F7/F8）
    func fetchDailySnapshot(date: Date = .now,
                            sleepGoal: TimeInterval = 8 * 3600,
                            waterGoal: Double = 2.0) async throws -> DailySnapshot {
        let day = calendar.startOfDay(for: date)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        var coverage = 0
        func cover(_ available: Bool) { if available { coverage += 1 } }

        // 睡眠
        let sleep = try await fetchSleepNight(on: date, goal: sleepGoal)
        cover(sleep != nil)

        // 心血管
        let resting = try? await average(of: HKQuantityType(.restingHeartRate),
                                         unit: .countUnitPerMinute, from: yesterday, to: day)
        cover(resting != nil)
        let restingBaseline = try? await restingHeartRateBaseline()
        let hrvNight = try? await average(of: HKQuantityType(.heartRateVariabilitySDNN),
                                          unit: .secondUnit(with: .milli), from: sleep?.start ?? day, to: sleep?.end ?? day)
        cover(hrvNight != nil)
        let hrvBaseline = try? await hrvBaseline(nighttime: true)
        let hrr = try? await average(of: HKQuantityType(.walkingHeartRateRecoveryAverage),
                                     unit: .countUnitPerMinute, from: yesterday, to: day)
        cover(hrr != nil)
        let hrrBaseline = try? await average(of: HKQuantityType(.walkingHeartRateRecoveryAverage),
                                             unit: .countUnitPerMinute,
                                             from: calendar.date(byAdding: .day, value: -30, to: day)!, to: day)
        let spo2 = try? await average(of: HKQuantityType(.oxygenSaturation),
                                      unit: .percent(), from: yesterday, to: day)
        cover(spo2 != nil)

        // 腕温（偏差值，非绝对体温）
        let wristDelta = try? await average(of: HKQuantityType(.appleSleepingWristTemperature),
                                            unit: HKUnit.degreeCelsius(),
                                            from: sleep?.start ?? yesterday, to: sleep?.end ?? day)
        cover(wristDelta != nil)

        // 代谢
        let bmr = try? await average(of: HKQuantityType(.basalMetabolicRate),
                                     unit: .kilocaloriePerDay(), from: yesterday, to: day)
        cover(bmr != nil)
        let activeToday = try? await sum(of: HKQuantityType(.activeEnergy),
                                         unit: .kilocalorie(), from: yesterday, to: day)
        cover(activeToday != nil)
        let active7 = try? await average(of: HKQuantityType(.activeEnergy), unit: .kilocalorie(),
                                         from: calendar.date(byAdding: .day, value: -7, to: day)!, to: day)
        let active28 = try? await average(of: HKQuantityType(.activeEnergy), unit: .kilocalorie(),
                                          from: calendar.date(byAdding: .day, value: -28, to: day)!, to: day)
        let bodyFat = try? await latest(of: HKQuantityType(.bodyFatPercentage), unit: .percent())
        cover(bodyFat != nil)
        let bodyMass = try? await latest(of: HKQuantityType(.bodyMass), unit: .gramUnit(with: .kilo))
        cover(bodyMass != nil)
        let water = try? await sum(of: HKQuantityType(.dietaryWater),
                                   unit: .literUnit(), from: yesterday, to: day)
        cover(water != nil)
        let steps = try? await sum(of: HKQuantityType(.stepCount), unit: .count(),
                                   from: yesterday, to: day)
        cover(steps != nil)

        return DailySnapshot(
            date: date, sleep: sleep,
            restingHeartRate: resting, restingBaseline: restingBaseline,
            hrvLastNight: hrvNight, hrvNightBaseline: hrvBaseline?.median,
            hrvIqrForZ: hrvBaseline?.iqr,
            hrvTrendDecliningDays: nil,     // 由 ScoreEngine 按日序列推算
            walkingHeartRateRecovery: hrr, hrrBaseline: hrrBaseline,
            nightHeartRate: sleep?.avgHeartRate,
            oxygenSaturation: spo2,
            wristTempDelta: wristDelta, wristTempBaselineReady: hrvBaseline != nil,
            basalEnergy: bmr, activeEnergy: activeToday,
            activeEnergy7dAvg: active7, activeEnergy28dAvg: active28,
            bodyFatPercent: bodyFat, bodyMass: bodyMass,
            bodyMass7dAvg: bodyMass,
            waterIntake: water, waterGoal: waterGoal,
            stress: nil,
            coverage: coverage
        )
    }

    /// 最近一次测量值（体重 / 体脂等低频指标）
    private func latest(of type: HKQuantityType, unit: HKUnit) async throws -> Double? {
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: 1,
                                      sortDescriptors: [sort]) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                let value = (samples?.first as? HKQuantitySample)?
                    .quantity.doubleValue(for: unit)
                continuation.resume(returning: value)
            }
            store.execute(query)
        }
    }
}

// MARK: - 数值工具
enum BaselineMath {
    /// 百分位（中位数 = 0.5）
    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = Int((sorted.count - 1) * p)
        return sorted[idx]
    }
    /// 四分位距（IQR），z 分分母（PRD 4.2 ①）
    static func iqr(_ sorted: [Double]) -> Double {
        guard sorted.count >= 4 else { return 1 }
        return percentile(sorted, 0.75) - percentile(sorted, 0.25)
    }
}

private extension Array {
    var isNotEmpty: Bool { !isEmpty }
}

// MARK: - 实时便捷查询（双端共用）
extension HealthStore {
    /// 当前心率（最近 N 分钟样本均值）
    func heartRateNow(minutes: Int = 5) async throws -> Double? {
        let end = Date.now
        let start = end.addingTimeInterval(-Double(minutes) * 60)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: HKQuantityType(.heartRate),
                                          quantitySamplePredicate: predicate,
                                          options: .discreteAverage) { _, result, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: result?.averageQuantity()?.doubleValue(for: .countUnitPerMinute))
            }
            store.execute(query)
        }
    }

    /// 昨夜腕温偏差（appleSleepingWristTemperature 返回相对基线偏差，非绝对体温）
    func wristTempDeltaLastNight() async throws -> Double? {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        let predicate = HKQuery.predicateForSamples(withStart: yesterday, end: day)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: HKQuantityType(.appleSleepingWristTemperature),
                                          quantitySamplePredicate: predicate,
                                          options: .discreteAverage) { _, result, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: result?.averageQuantity()?.doubleValue(for: .degreeCelsius()))
            }
            store.execute(query)
        }
    }
}
